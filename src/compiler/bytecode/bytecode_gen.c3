module compiler::bytecode;
import compiler::analyzer;
import common::stack;
import globals;
import compiler;
import runtime;
import log;
import debug;
import std::collections::list;

alias Byte = char;

faultdef BYTECODE_GEN_ERROR;
enum BCGenResult : char
{
	OK,
	ERROR,
}

struct BCGenerator
{
	ProgramAst* inputAst; // input
	SymbolTable* symbolTable; // input
	MirProgram* mirInput; // input
	BCProgram bcOutput; // output
	List{short} symbolToGlobal; // temp, Indexed by SymbolIdx
	List{short} symbolToOffset; // temp, Indexed by SymbolIdx
	List{short} mirRegToOffset; // temp, Indexed by MirRegisterID
	List{TypeInfo} mirRegToType; // temp, Indexed by MirRegisterID
	Allocator outputAllocator;
	int currentFrameOffset;
	short globalOffset;
	short localFrameOffset;
	bool hadError;
}

fn BCProgram? generate_bytecode(ProgramAst* ast, SymbolTable* symbolTable, MirProgram* mirProgram, Allocator outputAllocator)
{
	BCGenerator generator = { };
	generator.init(ast, symbolTable, mirProgram, outputAllocator);
	defer generator.deinit();
	BCGenResult result = generator.run();
	if (result != BCGenResult.OK)
	{
		return BYTECODE_GEN_ERROR~;
	}
	return generator.bcOutput;
}


fn void BCGenerator.init(BCGenerator* this, ProgramAst* ast, SymbolTable* symbolTable, MirProgram* mirProgram, Allocator outputAllocator)
{
	this.inputAst = ast;
	this.symbolTable = symbolTable;
	this.mirInput = mirProgram;
	this.outputAllocator = outputAllocator;
	this.bcOutput.init(outputAllocator);
	this.symbolToGlobal.init(mem);
	this.symbolToOffset.init(mem);
	this.mirRegToOffset.init(mem);
	this.mirRegToType.init(mem);
}

fn void BCGenerator.deinit(BCGenerator* this)
{
	this.symbolToGlobal.free();
	this.symbolToOffset.free();
	this.mirRegToOffset.free();
	this.mirRegToType.free();
}

fn BCGenResult BCGenerator.run(BCGenerator* this)
{
	// MIR and bytecode functions deliberately use the same stable index.
	foreach (mirFunctionIdx, &func : this.mirInput.functions)
	{
		BCFunction functionResult = { .symbolIdx = func.symbolIdx };
		BCFunctionIdx funcIdx     = this.push_func_get_idx(&functionResult);
		assert(funcIdx == mirFunctionIdx);
		if (func.kind == CallTargetKind.FREE_FUN)
		{
			Decl* sourceFunction = &this.inputAst.declarations[func.sourceFnDecl];
			String functionName  = this.inputAst.names[sourceFunction.nameIdx].text();
			if (functionName == "program")
			{
				this.bcOutput.entryFunctionIdx = funcIdx;
			}
		}
	}

	common::list_append_fill{short}(&this.symbolToGlobal, runtime::NO_OFFSET, this.symbolTable.symbols.len());
	foreach (&global : this.mirInput.globals)
	{
		this.bind_global_symbol_get_offset(global.symbolIdx);
	}
	this.bcOutput.globalMemorySize = common::align_offset(this.globalOffset, (short)uptr::alignment);
	common::list_append_fill{char}(&this.bcOutput.globalInitialData, 0, (sz)this.bcOutput.globalMemorySize);
	foreach (&global : this.mirInput.globals)
	{
		this.write_global_initial_value(global);
	}

	// Second pass: actually lower the function instructions
	foreach (funcIdx, &func : this.mirInput.functions)
	{
		if (func.kind == CallTargetKind.NATIVE_FUN) continue;
		this.currentFrameOffset = 0;
		this.localFrameOffset = 0;
		this.prepare_func_bindings(func);
		this.lower_fun(func, (BCFunctionIdx)funcIdx);
	}
	optimize(&this.bcOutput);

	if (this.hadError)
	{
		return BCGenResult.ERROR;
	}
	else
	{
		return BCGenResult.OK;
	}
}

fn void BCGenerator.write_global_initial_value(BCGenerator* this, MirGlobal* global)
{
	if (!global.hasInitializer)
	{
		return;
	}
	short offset      = this.symbolToGlobal[global.symbolIdx];
	Byte* destination = &this.bcOutput.globalInitialData[offset];
	switch (global.initialValue.kind)
	{
		case MirOperandKind.IMM_INT:    *(int*)destination = global.initialValue.immInt;
		case MirOperandKind.IMM_FLOAT:  *(float*)destination = global.initialValue.immFloat;
		case MirOperandKind.IMM_DOUBLE: *(double*)destination = global.initialValue.immDouble;
		case MirOperandKind.IMM_BOOL:   *(bool*)destination = global.initialValue.immBool;
		case MirOperandKind.IMM_STRING: *(StringIdx*)destination = this.push_string_imm_get_idx(global.initialValue.immString.text());
		case MirOperandKind.IMM_NULL:   return;
		default:                        unreachable("Unsupported static global initializer %s", global.initialValue.kind);
	}
}

fn void BCGenerator.lower_fun(BCGenerator* this, MirFunction* funcInput, BCFunctionIdx funcOutputIdx)
{
	BCFunction* funcOutput = &this.bcOutput.functions[funcOutputIdx];
	funcOutput.layoutStart = this.fun_frame_slots_len();

	SymbolIdx[] params = funcInput.params;
	// Bind all function parameters first! before anything else.
	// If we don't do this, if a parameter is used after a local, vm will read the wrong offset in the stack frame
	for (int i = 0; i < params.len; i++)
	{
		SymbolIdx parameterSymbol = params[i];
		// Reserves and records its offset.
		this.bind_symbol_get_offset(parameterSymbol);
	}

	funcOutput.blocksStart = this.blocks_len();

	for (int i = funcInput.blocksStart; i < funcInput.blocksEnd; i++)
	{
		BCBlockIdx loweredBlockIdx = this.lower_block(&this.mirInput.blocks[i], funcOutputIdx);
		this.lower_terminator(this.mirInput.blocks[i].terminator, loweredBlockIdx, funcInput.returnType);
	}
	funcOutput.layoutEnd = this.fun_frame_slots_len();
	funcOutput.blocksEnd = this.blocks_len();
	funcOutput.frameSize = common::align_offset(this.localFrameOffset, 8);
}


fn BCBlockIdx BCGenerator.lower_block(BCGenerator* this, MirBlock* mirBlock, BCFunctionIdx currentFuncidx)
{
	BCInstructionIdx instructionsLenBeforeLower = this.instructions_len();
	for (int i = mirBlock.instructionsStart; i < mirBlock.instructionsEnd; i++)
	{
		MirInstruction* mirInstruction = &this.mirInput.instructions[i];
		debug::@log_bytecode("lowering %s | type: %s", mirInstruction.opCode, mirInstruction.type.type);
		switch (mirInstruction.opCode)
		{
			case MirOpCode.EQ:            this.lower_cmp_op(BCOpCodeCategory.EQ, mirInstruction);
			case MirOpCode.NEQ:           this.lower_cmp_op(BCOpCodeCategory.NEQ, mirInstruction);
			case MirOpCode.LESS:          this.lower_cmp_op(BCOpCodeCategory.LESS, mirInstruction);
			case MirOpCode.LESS_EQ:       this.lower_cmp_op(BCOpCodeCategory.LESS_EQ, mirInstruction);
			case MirOpCode.GREATER:       this.lower_cmp_op(BCOpCodeCategory.GREATER, mirInstruction);
			case MirOpCode.GREATER_EQ:    this.lower_cmp_op(BCOpCodeCategory.GREATER_EQ, mirInstruction);
			case MirOpCode.AND:           this.lower_cmp_op(BCOpCodeCategory.AND, mirInstruction);
			case MirOpCode.OR:            this.lower_cmp_op(BCOpCodeCategory.OR, mirInstruction);
			case MirOpCode.ADD:           this.lower_math_op(BCOpCodeCategory.ADD, mirInstruction);
			case MirOpCode.SUB:           this.lower_math_op(BCOpCodeCategory.SUB, mirInstruction);
			case MirOpCode.NEG:           this.lower_negate(mirInstruction);
			case MirOpCode.MUL:           this.lower_math_op(BCOpCodeCategory.MUL, mirInstruction);
			case MirOpCode.DIV:           this.lower_math_op(BCOpCodeCategory.DIV, mirInstruction);
			case MirOpCode.ECHO:          this.lower_echo(mirInstruction);
			case MirOpCode.ALLOC_GC:      this.lower_alloc(mirInstruction, true);
			case MirOpCode.ALLOC_ARRAY:   this.lower_alloc_array(mirInstruction);
			case MirOpCode.LOAD:          this.lower_load(mirInstruction);
			case MirOpCode.ADDR:          this.lower_address(mirInstruction);
			case MirOpCode.INDEX_ADDR:    this.lower_index_address(mirInstruction);
			case MirOpCode.CHECK_NONNULL: this.lower_check_nonnull(mirInstruction);
			case MirOpCode.STORE:         this.lower_store(mirInstruction);
			case MirOpCode.CALL:          this.lower_call(mirInstruction);
			case MirOpCode.AS:            this.lower_cast(mirInstruction);
			case MirOpCode.ZERO_BYTES:    this.lower_zero_bytes(mirInstruction);
			default:                      unreachable("Instruction \"%s\" is unsupported by compiler", mirInstruction.opCode);
		}
	}
	BCBlock block = { .instructionsStart = instructionsLenBeforeLower, .instructionsEnd = this.instructions_len() };
	return this.push_block_get_idx(&block);
}


fn void BCGenerator.store_value(BCGenerator* this, MirInstruction* mirInstruction, MirOperand val, short destOffset)
{
	BCInstruction instruction = { };
	switch (val.kind)
	{
		case MirOperandKind.REGISTER:
			ushort bytesToMove = 0;
			BCOpCode opCode = select_mov_op_code(mirInstruction.type, &bytesToMove);
			short srcOffset = this.mirRegToOffset[val.regId];
			instruction.destOffset = destOffset;
			instruction.leftOffset = srcOffset;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.opCode = opCode;
			instruction.byteCount = bytesToMove;
			instruction.immKind = opCode == BCOpCode.MOV_BYTES ? BCOperandKind.SIZE : BCOperandKind.INVALID;
		case MirOperandKind.IMM_INT:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immInt = val.immInt;
			instruction.opCode = BCOpCode.CONSTI;
			instruction.immKind = BCOperandKind.IMM_INT;
		case MirOperandKind.IMM_RUNE:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immRune = val.immRune;
			instruction.opCode = BCOpCode.CONSTR;
			instruction.immKind = BCOperandKind.IMM_RUNE;
		case MirOperandKind.IMM_FLOAT:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immFloat = val.immFloat;
			instruction.opCode = BCOpCode.CONSTF;
			instruction.immKind = BCOperandKind.IMM_FLOAT;
		case MirOperandKind.IMM_DOUBLE:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immDouble = val.immDouble;
			instruction.opCode = BCOpCode.CONSTD;
			instruction.immKind = BCOperandKind.IMM_DOUBLE;
		case MirOperandKind.IMM_BOOL:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immBool = val.immBool;
			instruction.opCode = BCOpCode.CONSTB;
			instruction.immKind = BCOperandKind.IMM_BOOL;
		case MirOperandKind.IMM_STRING:
			instruction.destOffset = destOffset;
			instruction.leftOffset = runtime::NO_OFFSET;
			instruction.rightOffset = runtime::NO_OFFSET;
			instruction.immStringIdx = this.push_string_imm_get_idx(val.immString.text());
			instruction.opCode = BCOpCode.CONSTS;
			instruction.immKind = BCOperandKind.IMM_STRING;
		default:
			log::errlogn("Unsupported store op for %s", val.kind);
			this.hadError = true;
	}
	this.bcOutput.instructions.push(instruction);
}

fn void BCGenerator.lower_zero_bytes(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source = this.mirInput.operands[mirInstruction.operandsStart];
	BCPlace place     = this.bind_place(&this.mirInput.places[source.placeIdx]);
	assert(place.kind == BCPlaceKind.LOCAL);
	BCInstruction instruction = {
		.destOffset = place.baseOffset + place.fieldOffset,
		.leftOffset = runtime::NO_OFFSET,
		.rightOffset = runtime::NO_OFFSET,
		.immInt = runtime::NO_OFFSET,
		.opCode = BCOpCode.ZERO_BYTES,
		.byteCount = mirInstruction.type.size(),
		.immKind = BCOperandKind.SIZE,
	};
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.lower_load(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source = this.mirInput.operands[mirInstruction.operandsStart];
	BCPlace place     = this.bind_place(&this.mirInput.places[source.placeIdx]);
	short destOffset  = this.bind_mir_register_get_offset(mirInstruction.result, mirInstruction.type);
	this.load_place(place, mirInstruction.type, destOffset);
}

fn void BCGenerator.lower_address(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source = this.mirInput.operands[mirInstruction.operandsStart];
	assert(source.kind == MirOperandKind.PLACE);
	BCPlace place    = this.bind_place(&this.mirInput.places[source.placeIdx]);
	short destOffset = this.bind_mir_register_get_offset(mirInstruction.result, mirInstruction.type);
	BCInstruction instruction = {
		.destOffset = destOffset,
		.rightOffset = runtime::NO_OFFSET,
		.immKind = BCOperandKind.INVALID,
	};
	switch (place.kind)
	{
		case BCPlaceKind.LOCAL:
			instruction.opCode = BCOpCode.LOCAL_ADDR;
			instruction.leftOffset = place.baseOffset + place.fieldOffset;
		case BCPlaceKind.GLOBAL:
			instruction.opCode = BCOpCode.GLOBAL_ADDR;
			instruction.leftOffset = place.baseOffset + place.fieldOffset;
		case BCPlaceKind.INDIRECT:
			instruction.leftOffset = place.baseOffset;
			if (place.fieldOffset == 0)
			{
				instruction.opCode = BCOpCode.MOV_REF;
			}
			else
			{
				instruction.opCode = BCOpCode.OFFSET_ADDR;
				instruction.immInt = place.fieldOffset;
				instruction.immKind = BCOperandKind.IMM_INT;
			}
	}
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.lower_index_address(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand base  = this.mirInput.operands[mirInstruction.operandsStart];
	MirOperand index = this.mirInput.operands[(sz)mirInstruction.operandsStart + 1];
	assert(base.kind == MirOperandKind.REGISTER);
	short baseOffset  = this.bind_operand_get_offset(base, this.get_type_from_operand(&base));
	short indexOffset = this.bind_operand_get_offset(index, analyzer::make_type(ValueType.INT));
	short destOffset  = this.bind_mir_register_get_offset(mirInstruction.result, mirInstruction.type);
	BCInstruction instruction = {
		.opCode = BCOpCode.INDEX_ADDR,
		.destOffset = destOffset,
		.leftOffset = baseOffset,
		.rightOffset = indexOffset,
		.typeInfoIdx = this.push_typeinfo_get_idx(mirInstruction.arrayType),
		.immKind = BCOperandKind.TYPE_INFO,
	};
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.lower_check_nonnull(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source = this.mirInput.operands[mirInstruction.operandsStart];
	assert(source.kind == MirOperandKind.REGISTER);
	short sourceOffset = this.bind_operand_get_offset(source, this.get_type_from_operand(&source));
	BCInstruction instruction = {
		.opCode = BCOpCode.CHECK_NONNULL,
		.destOffset = runtime::NO_OFFSET,
		.leftOffset = sourceOffset,
		.rightOffset = runtime::NO_OFFSET,
		.immKind = BCOperandKind.INVALID,
	};
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.load_value(BCGenerator* this, TypeInfo typeInfo, short srcOffset, short destOffset)
{
	ushort bytesToMove = 0;
	BCOpCode opCode    = select_mov_op_code(typeInfo, &bytesToMove);
	BCInstruction instruction = {
		.destOffset = destOffset,
		.leftOffset = srcOffset,
		.rightOffset = runtime::NO_OFFSET,
		.immInt = runtime::NO_OFFSET,
		.opCode = opCode,
		.byteCount = bytesToMove,
		.immKind = opCode == BCOpCode.MOV_BYTES ? BCOperandKind.SIZE : BCOperandKind.INVALID,
	};
	this.bcOutput.instructions.push(instruction);
}

fn void BCGenerator.lower_store(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand dest   = this.mirInput.operands[mirInstruction.operandsStart];
	MirOperand source = this.mirInput.operands[(sz)mirInstruction.operandsStart + 1];
	BCPlace place     = this.bind_place(&this.mirInput.places[dest.placeIdx]);
	if (place.kind == BCPlaceKind.LOCAL)
	{
		// Keep direct stores, including immediates, on the existing path.
		this.store_value(mirInstruction, source, place.baseOffset + place.fieldOffset);
		return;
	}

	short sourceOffset = this.bind_operand_get_offset(source, mirInstruction.type);
	BCInstruction instruction = {
		.leftOffset = sourceOffset,
		.byteCount = mirInstruction.type.size(),
		.immKind = BCOperandKind.SIZE,
	};
	if (place.kind == BCPlaceKind.GLOBAL)
	{
		instruction.opCode = BCOpCode.STORE_GLOBAL;
		instruction.destOffset = place.baseOffset + place.fieldOffset;
		instruction.rightOffset = runtime::NO_OFFSET;
	}
	else
	{
		instruction.opCode = BCOpCode.STORE_BORROW;
		instruction.destOffset = place.baseOffset;
		instruction.rightOffset = place.fieldOffset;
	}
	this.push_instruction_get_idx(&instruction);
}


fn void BCGenerator.lower_echo(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand left      = this.mirInput.operands[mirInstruction.operandsStart];
	// Bind what we're trying to "echo" to a specific offset in the current stack-frame slots
	short leftOffset     = this.bind_operand_get_offset(left, mirInstruction.type);
	BCOpCode finalOpCode = select_echo_op_code(mirInstruction.type);
	TypeInfo typeInfo    = { .structTypeIndex = common::NOT_STRUCT, .arraySize = common::NO_LENGTH };
	if (finalOpCode == BCOpCode.ECHO_REF || finalOpCode == BCOpCode.ECHO_ARR)
	{
		typeInfo = mirInstruction.type;
	}
	BCInstruction instruction = {
		.destOffset = runtime::NO_OFFSET,
		.leftOffset = leftOffset,
		.rightOffset = runtime::NO_OFFSET,
		.typeInfoIdx = this.push_typeinfo_get_idx(typeInfo),
		.opCode = finalOpCode,
		.immKind = finalOpCode == BCOpCode.ECHO_REF ? BCOperandKind.TYPE_INFO : BCOperandKind.INVALID,
	};
	this.bcOutput.instructions.push(instruction);
}


fn void BCGenerator.lower_negate(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source  = this.mirInput.operands[mirInstruction.operandsStart];
	short sourceOffset = this.bind_operand_get_offset(source, mirInstruction.type);
	short destOffset   = this.bind_mir_register_get_offset(mirInstruction.result, mirInstruction.type);
	BCOpCode opCode;
	switch (mirInstruction.type.type)
	{
		case ValueType.INT:    opCode = BCOpCode.NEGI;
		case ValueType.FLOAT:  opCode = BCOpCode.NEGF;
		case ValueType.DOUBLE: opCode = BCOpCode.NEGD;
		default:               unreachable();
	}
	// Unary instructions read leftOffset and write destOffset; there is no right operand.
	this.bcOutput.instructions.push(
		{
			.opCode = opCode,
			.destOffset = destOffset,
			.leftOffset = sourceOffset,
			.rightOffset = runtime::NO_OFFSET,
			.immKind = BCOperandKind.INVALID,
		}
	);
}

fn void BCGenerator.lower_math_op(BCGenerator* this, BCOpCodeCategory opCodeCategory, MirInstruction* mirInstruction)
{
	MirRegisterID mirResult = mirInstruction.result;
	MirOperand left         = this.mirInput.operands[mirInstruction.operandsStart];
	MirOperand right        = this.mirInput.operands[(sz)mirInstruction.operandsStart + 1];
	// Bind operands to specific offsets in the current stack-frame slots
	short leftOffset        = this.bind_operand_get_offset(left, mirInstruction.type);
	short rightOffset       = this.bind_operand_get_offset(right, mirInstruction.type);
	short destOffset        = this.bind_mir_register_get_offset(mirResult, mirInstruction.type);
	BCOpCode finalOpCode    = select_math_op_code(mirInstruction.type, opCodeCategory);
	BCInstruction instruction = {
		.destOffset = destOffset,
		.leftOffset = leftOffset,
		.rightOffset = rightOffset,
		.immInt = runtime::NO_OFFSET,
		.opCode = finalOpCode,
		.immKind = BCOperandKind.INVALID,
	};
	this.bcOutput.instructions.push(instruction);
}


fn void BCGenerator.lower_cmp_op(BCGenerator* this, BCOpCodeCategory opCodeCategory, MirInstruction* mirInstruction)
{
	MirRegisterID mirResult = mirInstruction.result;
	MirOperand left         = this.mirInput.operands[mirInstruction.operandsStart];
	MirOperand right        = this.mirInput.operands[(sz)mirInstruction.operandsStart + 1];
	// Create a return type that is always bool, because comparison can never return anything else
	TypeInfo boolType       = { .structTypeIndex = common::NOT_STRUCT, .type = ValueType.BOOL, .refToType = ValueType.NULL, .arraySize = common::NO_LENGTH };
	// Operand type is assumed to be uniform once we reach byecode (equal types)
	TypeInfo operandsType   = this.get_type_from_operand(&left);
	// Bind operands to specific offsets in the current stack-frame slots
	short leftOffset        = this.bind_operand_get_offset(left, operandsType);
	short rightOffset       = this.bind_operand_get_offset(right, operandsType);
	short destOffset        = this.bind_mir_register_get_offset(mirResult, boolType);
	BCOpCode finalOpCode    = select_cmp_op_code(operandsType, opCodeCategory);
	BCInstruction instruction = {
		.destOffset = destOffset,
		.leftOffset = leftOffset,
		.rightOffset = rightOffset,
		.immInt = runtime::NO_OFFSET,
		.opCode = finalOpCode,
		.immKind = BCOperandKind.INVALID,
	};
	this.bcOutput.instructions.push(instruction);
}

fn void BCGenerator.lower_alloc(BCGenerator* this, MirInstruction* mirInstruction, bool tracked)
{
	MirRegisterID dest = mirInstruction.result;
	MirOperand source  = this.mirInput.operands[mirInstruction.operandsStart];
	// example:
	// int& a = new int& {12} lowers to:
	// _r0 = alloc_gc REF->INT 12
	// store REF->INT _2, _r0

	// srcType is int it maps to  12's type
	// allocType is int& because we're alllocating a handle to an int which is always uptr sized
	TypeInfo srcType   = this.get_type_from_operand(&source);
	TypeInfo allocType = mirInstruction.type;

	short sourceOffset      = this.bind_operand_get_offset(source, srcType);
	// alloc results always map to a register
	short destinationOffset = this.bind_mir_register_get_offset(dest, allocType);
	BCInstruction instruction = {
		.opCode = BCOpCode.ALLOC_GC,
		.destOffset = destinationOffset,
		.leftOffset = sourceOffset,
		.rightOffset = runtime::NO_OFFSET,
		.typeInfoIdx = this.push_typeinfo_get_idx(allocType),
		.immKind = BCOperandKind.TYPE_INFO,
	};
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.lower_alloc_array(BCGenerator* this, MirInstruction* mirInstruction)
{
	// Get the size of the allocation
	MirOperand lengthOperand = this.mirInput.operands[mirInstruction.operandsStart];
	TypeInfo lengthType      = this.get_type_from_operand(&lengthOperand);
	TypeInfo arrayType       = mirInstruction.type;

	// lengthOffset is where the array starts in the local frame
	short lengthOffset      = this.bind_operand_get_offset(lengthOperand, lengthType);
	short destinationOffset = this.bind_mir_register_get_offset(mirInstruction.result, arrayType);

	BCInstruction instruction = {
		.opCode = BCOpCode.ALLOC_ARRAY,
		.destOffset = destinationOffset,
		.leftOffset = lengthOffset,
		.rightOffset = runtime::NO_OFFSET,
		.typeInfoIdx = this.push_typeinfo_get_idx(arrayType),
		.immKind = BCOperandKind.TYPE_INFO,
	};
	this.push_instruction_get_idx(&instruction);
}


fn void BCGenerator.lower_terminator(BCGenerator* this, MirTerminatorIdx terminatorIdx, BCBlockIdx currentBlockIdx, TypeInfo typeInfo)
{
	MirTerminator term                = this.mirInput.terminators[terminatorIdx];
	short returnSourceOffset          = runtime::NO_OFFSET;
	BCInstructionIdx terminatorsStart = this.instructions_len();
	switch (term.opCode)
	{
		case MirTerminatorOp.RETURN:
			{
				if (term.operandsStart < term.operandsEnd)
				{
					MirOperand returnOperand = this.mirInput.operands[term.operandsStart];
					returnSourceOffset = this.bind_operand_get_offset(returnOperand, typeInfo);
				}

				BCInstruction instruction = {
					.destOffset = runtime::NO_OFFSET,
					.leftOffset = returnSourceOffset,
					.rightOffset = runtime::NO_OFFSET,
					.opCode = BCOpCode.RETURN,
					.immKind = BCOperandKind.INVALID,
				};

				this.bcOutput.instructions.push(instruction);
			}
		case MirTerminatorOp.BRANCH:
			{
				MirOperand condition   = this.mirInput.operands[term.operandsStart];
				MirBlockIdx ifBlock    = this.mirInput.operands[(sz)term.operandsStart + 1].blockIdx;
				MirBlockIdx elseBlock  = this.mirInput.operands[(sz)term.operandsStart + 2].blockIdx;
				TypeInfo conditionType = { .structTypeIndex = common::NOT_STRUCT, .type = ValueType.BOOL, .refToType = ValueType.NULL, .arraySize = common::NO_LENGTH };
				short conditionOffset  = this.bind_operand_get_offset(condition, conditionType);
				BCInstruction elseInstruction = {
					.destOffset = runtime::NO_OFFSET,
					.leftOffset = conditionOffset,
					.rightOffset = runtime::NO_OFFSET,
					.opCode = BCOpCode.BRANCH_IF_FALSE,
					.blockToJumpTo = elseBlock,
					.immKind = BCOperandKind.BLOCK,
				};
				BCInstruction thenInstruction = {
					.destOffset = runtime::NO_OFFSET,
					.leftOffset = runtime::NO_OFFSET,
					.rightOffset = runtime::NO_OFFSET,
					.opCode = BCOpCode.JUMP,
					.blockToJumpTo = ifBlock,
					.immKind = BCOperandKind.BLOCK,
				};
				// Push these instruction in "else" then "then" order.
				// This is because branch is "branch if false", so a true condition should ignore it and continue to the unconditional jump:
				// BRANCH_IF_FALSE cond, elseBlock
				// UNCONDITIONAL JMP     thenBlock
				this.bcOutput.instructions.push(elseInstruction);
				this.bcOutput.instructions.push(thenInstruction);
			}
		case MirTerminatorOp.JUMP:
			{
				MirBlockIdx destBlock = this.mirInput.operands[term.operandsStart].blockIdx;
				BCInstruction instruction = {
					.destOffset = runtime::NO_OFFSET,
					.leftOffset = runtime::NO_OFFSET,
					.rightOffset = runtime::NO_OFFSET,
					.opCode = BCOpCode.JUMP,
					.blockToJumpTo = destBlock,
					.immKind = BCOperandKind.BLOCK,
				};
				this.bcOutput.instructions.push(instruction);
			}
		default:
			{
				log::errlogn("Unsupported op %s", term.opCode);
				this.hadError = true;
			}
	}

	this.bcOutput.blocks[currentBlockIdx].terminatorsStart = terminatorsStart;
	this.bcOutput.blocks[currentBlockIdx].terminatorsEnd = this.instructions_len();
}

fn void BCGenerator.lower_cast(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand source   = this.mirInput.operands[mirInstruction.operandsStart];
	TypeInfo sourceType = this.get_type_from_operand(&source);
	TypeInfo targetType = mirInstruction.type;

	short sourceOffset      = this.bind_operand_get_offset(source, sourceType);
	short destinationOffset = this.bind_mir_register_get_offset(mirInstruction.result, targetType);
	BCInstruction instruction = {
		.opCode = BCOpCode.CAST,
		.leftOffset = sourceOffset,
		.rightOffset = runtime::NO_OFFSET,
		.destOffset = destinationOffset,
		.castKind = select_cast_kind(sourceType, targetType),
		.immKind = BCOperandKind.CAST_TYPE,
	};
	this.push_instruction_get_idx(&instruction);
}

fn void BCGenerator.lower_call(BCGenerator* this, MirInstruction* mirInstruction)
{
	MirOperand callee           = this.mirInput.operands[mirInstruction.operandsStart];
	MirFunction* calleeFunction = &this.mirInput.functions[callee.fnCalleeIdx];
	// Lower all call arguments
	BCArgIdx argsStart          = (BCArgIdx)this.bcOutput.callArgs.len();
	short argsCount             = 0;
	short calleeParamOffset     = 0;
	assert((sz)(mirInstruction.operandsEnd - mirInstruction.operandsStart - 1) == calleeFunction.params.len);
	for (int k = mirInstruction.operandsStart + 1; k < mirInstruction.operandsEnd; k++)
	{
		BCCallArg argument       = { };
		BCArgIdx argIdx          = this.push_callarg_get_idx(&argument);
		SymbolIdx paramSymbolIdx = calleeFunction.params[(int)argsCount];
		Symbol* paramSymbol      = &this.symbolTable.symbols[paramSymbolIdx];
		TypeInfo argType         = paramSymbol.type;
		ParamPassMode passMode   = paramSymbol.passMode;
		bool isBorrow            = passMode != ParamPassMode.VALUE;
		short argAlignment       = isBorrow ? (short)uptr::alignment : (short)argType.alignment();
		calleeParamOffset = common::align_offset(calleeParamOffset, argAlignment);
		BCCallArg* callArg = &this.bcOutput.callArgs[argIdx];
		callArg.isBorrow = isBorrow;
		callArg.type = argType.type;
		callArg.typeInfoIdx = this.push_typeinfo_get_idx(argType);
		callArg.calleeOffset = calleeParamOffset;
		if (isBorrow)
		{
			MirOperand argOperand = this.mirInput.operands[k];
			assert(argOperand.kind == MirOperandKind.PLACE);
			BCPlace place = this.bind_place(&this.mirInput.places[argOperand.placeIdx]);
			if (place.kind == BCPlaceKind.GLOBAL)
			{
				place = { .kind = BCPlaceKind.INDIRECT, .baseOffset = this.get_place_address(place) };
			}
			callArg.callerOffset = place.baseOffset;
			callArg.projectionOffset = place.fieldOffset;
			// Indirect places already hold the address to forward to the callee.
			callArg.callerIsBorrow = place.kind == BCPlaceKind.INDIRECT;
			callArg.size = (short)uptr::size;
			// Analysis guarantees that the argument place is compatible with the borrow mode.
		}
		else
		{
			callArg.callerOffset = this.bind_operand_get_offset(this.mirInput.operands[k], argType);
			callArg.size = (short)argType.size();
		}
		calleeParamOffset += this.bcOutput.callArgs[argIdx].size;
		argsCount++;
	}
	BCArgIdx argsEnd       = argsStart + argsCount;
	short returnDestOffset = runtime::NO_OFFSET;
	short returnSize       = 0;
	if (mirInstruction.type.type != ValueType.NULL)
	{
		returnDestOffset = this.bind_mir_register_get_offset(mirInstruction.result, mirInstruction.type);
		returnSize = (short)mirInstruction.type.size();
	}
	// Create call info
	BCCallInfo callInfo = {
		.calleeIdx = callee.fnCalleeIdx,
		.argsStart = argsStart,
		.argsEnd = argsEnd,
		.returnDestOffset = returnDestOffset,
		.returnSize = returnSize,
	};
	bool isNative = calleeFunction.kind == CallTargetKind.NATIVE_FUN || calleeFunction.kind == CallTargetKind.NATIVE_METHOD;
	if (isNative) callInfo.nativeFnIdx = calleeFunction.nativeFnIdx;
	BCCallInfoIdx infoIdx = this.push_callinfo_get_idx(&callInfo);
	BCInstruction instruction = {
		.destOffset = returnDestOffset,
		.leftOffset = runtime::NO_OFFSET,
		.rightOffset = runtime::NO_OFFSET,
		.opCode = isNative ? BCOpCode.CALL_NATIVE : BCOpCode.CALL,
		.callInfoIdx = infoIdx,
		.immKind = BCOperandKind.FUNCTION,
	};
	this.push_instruction_get_idx(&instruction);
}
