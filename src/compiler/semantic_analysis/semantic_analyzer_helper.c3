module compiler::analyzer;
import compiler;
import common;
import globals;
import std::collections::list;
import log;
import debug;

TypeInfo nullType = { .type = ValueType.NULL, .refToType = ValueType.NULL, .structTypeIndex = common::NOT_STRUCT, .arraySize = common::NO_LENGTH };


fn bool SemanticAnalyzer.is_in_method(SemanticAnalyzer* this)
{
	return this.scopes.size > 0 && this.scopes.peek().insideMethod;
}

<*
 Helper to convert a TypeAst to a TypeResult we can use for analysis. Conversion can fail if the user program
 has incorrect type usage. This function will spit out errors to the user using stderr
*>
fn TypeResult SemanticAnalyzer.create_type_from_ast(SemanticAnalyzer* this, TypeAst* input)
{
	Span span       = input.span;
	TypeInfo result = { .type = ValueType.NULL, .refToType = ValueType.NULL, .structTypeIndex = common::NOT_STRUCT, .arraySize = common::NO_LENGTH };
	switch (input.tokenType)
	{
		case TokenType.INTEGER_T: result.type = ValueType.INT;
		case TokenType.RUNE_T: result.type = ValueType.RUNE;
		case TokenType.FLOAT_T: result.type = ValueType.FLOAT;
		case TokenType.DOUBLE_T: result.type = ValueType.DOUBLE;
		case TokenType.BOOL_T: result.type = ValueType.BOOL;
		case TokenType.NULL: result.type = ValueType.NULL;
		case TokenType.RUNE_REF_GC: { result.type = ValueType.REF; result.refToType = ValueType.RUNE; }
		case TokenType.INT_REF_GC: { result.type = ValueType.REF; result.refToType = ValueType.INT; }
		case TokenType.FLOAT_REF_GC: { result.type = ValueType.REF; result.refToType = ValueType.FLOAT; }
		case TokenType.DOUBLE_REF_GC: { result.type = ValueType.REF; result.refToType = ValueType.DOUBLE; }
		case TokenType.BOOL_REF_GC: { result.type = ValueType.REF; result.refToType = ValueType.BOOL; }
		case TokenType.INT_REF_NOGC: { result.type = ValueType.PTR; result.refToType = ValueType.INT; }
		case TokenType.FLOAT_REF_NOGC: { result.type = ValueType.PTR; result.refToType = ValueType.FLOAT; }
		case TokenType.DOUBLE_REF_NOGC: { result.type = ValueType.PTR; result.refToType = ValueType.DOUBLE; }
		case TokenType.BOOL_REF_NOGC: { result.type = ValueType.PTR; result.refToType = ValueType.BOOL; }
		case TokenType.IDENTIFIER:
			SymbolIdx symbolIdx = NO_SYMBOL;
			TypeResult resolved = this.resolve_module_symbol(this.ast.names[input.nameIdx], input.qualifier, span, &symbolIdx);
			if (resolved.hadError) return resolved;
			Symbol* symbol = &this.symbolTable.symbols[symbolIdx];
			if (symbol.kind != SymbolKind.TYPE) return this.generic_error(ErrorKind.INVALID_TYPE, span);
			result = symbol.type;
			// Ref or Ptr type to structs
			if (input.referenceStorage != StorageKind.NONE)
			{
				result.type = input.referenceStorage == StorageKind.REF_GC ? ValueType.REF : ValueType.PTR;
				result.refToType = ValueType.STRUCT;
			}
		default: return this.type_error(ErrorKind.INVALID_TYPE, nullType, nullType, span);
	}
	// Did we just parse an array or single value? If arrayStorage exists, then it's an array
	if (input.arrayStorage != StorageKind.NONE)
	{
		result.arrBaseType = result.type;
		result.type = value_type_from_array_storage(input.arrayStorage);
		if (input.arrayStorage == StorageKind.INLINE)
		{
			result.arraySize = input.arraySize;
		}
	}
	return type_ok(result);
}

fn ValueType value_type_from_array_storage(StorageKind storageKind)
{
	switch (storageKind)
	{
		case StorageKind.INLINE: return ValueType.ARR_INLINE;
		case StorageKind.REF_GC: return ValueType.ARR_REF_GC;
		case StorageKind.REF_NOGC: return ValueType.ARR_REF_NOGC;
		case StorageKind.NONE: unreachable();
	}
}

fn TypeResult SemanticAnalyzer.register_module_symbols(SemanticAnalyzer* this)
{
	assert(this.ast.declarations.len() < int::max);
	foreach (&moduleAst : this.ast.moduleAsts)
	{
		// Functions and structs definition
		foreach (declIdx : moduleAst.moduleDeclarations)
		{
			Decl* decl          = &this.ast.declarations[declIdx];
			ModuleSymbolKey key = { .moduleId = decl.span.moduleId, .name = this.ast.names[decl.nameIdx] };
			if (this.symbolTable.moduleSymbols.has_key(key)) return this.generic_error(ErrorKind.SYMBOL_ALREADY_DECLARED, decl.span);
			SymbolIdx symbolIdx;
			if (decl.kind == DeclKind.STRUCT)
			{
				// Each declaration owns a layout index, including same-named structs in different modules.
				assert(globals::structTypes.len() < int::max);
				TypeInfo type = make_type(ValueType.STRUCT);
				type.structTypeIndex = (int)globals::structTypes.len();
				CompStructTypeInfo structTypeInfo = {
					.typeIndex = type.structTypeIndex,
					.name = globals::typeInfoStrings.get_or_intern(key.name.text()),
				};
				globals::structTypes.push(structTypeInfo);
				this.symbolTable.structDeclarations.push(declIdx);
				symbolIdx = this.symbols_len();
				this.symbolTable.symbols.push({ .kind = SymbolKind.TYPE, .name = key.name, .declIdx = declIdx, .type = type });
			}
			else if (decl.kind == DeclKind.FUNCTION)
			{
				// Add a temporary funcInfo that will be properly filled later on
				FunctionAnalysisInfo funcInfo = {
					.kind = CallTargetKind.FREE_FUN,
					.fnDeclIdx = declIdx,
					.returnType = nullType,
					.receiverSymbolIdx = NO_SYMBOL,
					.moduleId = decl.span.moduleId,
				};
				symbolIdx = this.declare_function(key.name, funcInfo);
			}
			this.symbolTable.declSymbols[declIdx] = symbolIdx;
			this.symbolTable.moduleSymbols.set(key, symbolIdx);
		}

		// Global variables (module-scope)
		foreach (stmtIdx : moduleAst.moduleVarDecls)
		{
			Stmt* stmt          = &this.ast.statements[stmtIdx];
			ModuleSymbolKey key = { .moduleId = stmt.span.moduleId, .name = this.ast.names[stmt.varDecl.nameIdx] };
			if (this.symbolTable.moduleSymbols.has_key(key)) return this.generic_error(ErrorKind.SYMBOL_ALREADY_DECLARED, stmt.span);
			SymbolIdx symbolIdx = this.symbols_len();
			this.symbolTable.symbols.push({ .kind = SymbolKind.GLOBAL_VAR, .name = key.name, .stmtIdx = stmtIdx, .type = nullType });
			this.symbolTable.stmtSymbols[stmtIdx] = symbolIdx;
			this.symbolTable.moduleSymbols.set(key, symbolIdx);
		}
	}
	return type_ok(nullType);
}

fn TypeResult SemanticAnalyzer.fill_globals(SemanticAnalyzer* this)
{
	foreach (&moduleAst : this.ast.moduleAsts)
	{
		for (sz i = 0; i < moduleAst.moduleVarDecls.len(); i++)
		{
			StmtIdx stmtIdx = (StmtIdx)moduleAst.moduleVarDecls[i];
			Stmt* stmt      = &this.ast.statements[stmtIdx];
			if (stmt.kind == StmtKind.DECL)
			{
				TypeResult lhsType = this.create_type_from_ast(&stmt.varDecl.type);
				if (lhsType.hadError)
				{
					return lhsType;
				}
				// If the type was valid, complete the global registered in its declaring module.
				SymbolIdx symbolIdx = this.symbolTable.stmtSymbols[stmtIdx];
				this.symbolTable.symbols[symbolIdx].type = lhsType.value;
				debug::@log_analysis("statement %s: %s is of type %s", stmt.kind, this.ast.names[stmt.varDecl.nameIdx].text(), lhsType.value.type);
				if (stmt.varDecl.init != parser::NO_IDX)
				{
					Expr* initExpr = &this.ast.expressions[stmt.varDecl.init];
					switch (initExpr.kind)
					{
						case ExprKind.INT: break;
						case ExprKind.FLOAT: break;
						case ExprKind.DOUBLE: break;
						case ExprKind.BOOL: break;
						case ExprKind.NULL: break;
						case ExprKind.STRING_LITERAL: break;
						default:
							return this.type_error(ErrorKind.INVALID_GLOBAL_INITIALIZER, nullType, lhsType.value, initExpr.span);
					}
					TypeResult rhsType = this.analyze_expr(stmt.varDecl.init);
					if (rhsType.hadError)
					{
						return rhsType;
					}
					if (!common::type_info_matches(lhsType.value, rhsType.value))
					{
						return this.type_error(ErrorKind.TYPE_MISMATCH, rhsType.value, lhsType.value, initExpr.span);
					}
				}
			}
			else
			{
				// If we have a global statement that is not a variable declaration, then we have a problem
				return this.type_error(ErrorKind.UNDECLARED_NAME, nullType, nullType, { });
			}
		}
	}
	return type_ok(nullType);
}

enum StructLayoutResult : char
{
	OK,
	DEFER,
	ERROR,
}

fn TypeResult SemanticAnalyzer.fill_structs_metadata(SemanticAnalyzer* this, List{DeclIdx} structDeclIndices)
{
	// Allocate a temporary list to track which structs managed to determine their metadata
	List{bool} done = { };
	done.init(&this.localAllocator, structDeclIndices.len());
	common::list_append_fill{bool}(&done, false, structDeclIndices.len());
	sz remaining = structDeclIndices.len();
	// Continue trying to loop through all structs determining their metadata.
	// If no progress was made in an iteration it must mean there's a circular reference
	while (remaining > 0)
	{
		bool madeProgress = false;
		for (int i = 0; i < (int)structDeclIndices.len(); i++)
		{
			// Already done, early out
			if (done[i])
			{
				continue;
			}

			DeclIdx declIdx           = structDeclIndices[i];
			StructLayoutResult result = this.try_fill_struct_field_info(declIdx);

			switch (result)
			{
				case StructLayoutResult.OK:
					done[i] = true;
					remaining--;
					madeProgress = true;
				case StructLayoutResult.DEFER: continue;  // Try again after other structs are laid out.
				case StructLayoutResult.ERROR: return this.errors[this.errors.len() - 1];
			}
		}
		// Break out. Special error for circular references
		if (!madeProgress)
		{
			foreach (idx, declIdx : structDeclIndices)
			{
				if (!done[idx]) return this.generic_error(ErrorKind.UNRESOLVED_STRUCT, this.ast.declarations[declIdx].span);
			}
		}
	}

	// Now do all the method info
	for (int i = 0; i < (int)structDeclIndices.len(); i++)
	{
		DeclIdx declIdx   = structDeclIndices[i];
		TypeResult result = this.fill_struct_method_info(declIdx);
		if (result.hadError) return result;
	}
	return type_ok(nullType);
}

<*
 Try to fill in a specific struct field metadata. Will return an enum value based on success, error, or defer.
 If defer is returned, it means the struct contains a field of another struct that still has undefined metadata,
 so it must be deferred to a later pass.
*>
fn StructLayoutResult SemanticAnalyzer.try_fill_struct_field_info(SemanticAnalyzer* this, DeclIdx declIdx)
{
	Decl* decl               = &this.ast.declarations[declIdx];
	ProgramAst* ast          = this.ast;
	int index                = this.symbolTable.symbols[this.symbolTable.declSymbols[declIdx]].type.structTypeIndex;
	CompStructTypeInfo* info = &globals::structTypes[index];

	// First pass: check if we can actually fill in the info
	StructLayoutResult fieldsAreDefined = this.check_fields_are_defined(decl);
	if (fieldsAreDefined != StructLayoutResult.OK) return fieldsAreDefined;

	// CompStructTypeInfo owns its data, so we must  init() it
	info.init();
	ushort offset   = 0;
	ushort maxAlign = 1;
	// Second pass: know we know we have all the field types declared, so fill in the info

	// Fiedls
	foreach (&field : decl.structDecl.fields)
	{
		TypeInfo fieldType = this.create_type_from_ast(&field.type).value;
		ushort fieldAlign  = fieldType.alignment();
		ushort fieldSize   = fieldType.size();
		// There's some ugliness with types and sizes, so make sure these casts are safe
		always_assert(offset < short::max);
		always_assert(fieldAlign < short::max);
		offset = (ushort)common::align_offset((short)offset, (short)fieldAlign);
		// FieldInfo is type information so it should be allocated in typeInfo string interner and allocator
		FieldInfo fieldInfo = {
			.name = globals::typeInfoStrings.get_or_intern(ast.names[field.nameIdx].text()),
			.typeInfo = fieldType,
			.offset = offset,
		};

		info.fieldInfos.push(fieldInfo);

		offset += fieldSize;
		maxAlign = max(maxAlign, fieldAlign);
	}

	// There's some ugliness with types and sizes, so make sure these casts are safe
	always_assert(offset < short::max);
	always_assert(maxAlign < short::max);
	info.fieldCount = (ushort)info.fieldInfos.len();
	info.alignmentInBytes = maxAlign;
	info.sizeInBytes = (ushort)common::align_offset((short)offset, (short)maxAlign);
	info.isDefined = true;
	return StructLayoutResult.OK;
}

fn TypeResult SemanticAnalyzer.fill_struct_method_info(SemanticAnalyzer* this, DeclIdx declIdx)
{
	Decl* decl                     = &this.ast.declarations[declIdx];
	ProgramAst* ast                = this.ast;
	int index                      = this.symbolTable.symbols[this.symbolTable.declSymbols[declIdx]].type.structTypeIndex;
	CompStructTypeInfo* structInfo = &globals::structTypes[index];
	// Methods
	foreach (&method : decl.structDecl.methods)
	{
		TypeResult returnType = this.create_type_from_ast(&method.returnType);
		if (returnType.hadError) return returnType;
		List{TypeInfo} methodParamTypes          = { };
		List{InternedString} methodParamNames    = { };
		List{ParamPassMode} methodParamPassModes = { };
		methodParamTypes.init(&globals::typeInfoAllocator, method.params.len());
		methodParamNames.init(&globals::typeInfoAllocator, method.params.len());
		methodParamPassModes.init(&globals::typeInfoAllocator, method.params.len());
		foreach (&param : method.params)
		{
			TypeResult methodParamType = this.create_type_from_ast(&param.type);
			if (methodParamType.hadError) return methodParamType;
			InternedString methodParamName    = globals::typeInfoStrings.get_or_intern(ast.names[param.nameIdx].text());
			ParamPassMode methodParamPassMode = param.passMode;
			methodParamTypes.push(methodParamType.value);
			methodParamNames.push(methodParamName);
			methodParamPassModes.push(methodParamPassMode);
		}
		MethodInfo methodInfo = {
			.name = globals::typeInfoStrings.get_or_intern(this.ast.names[method.nameIdx].text()),
			.returnType = returnType.value,
			.paramTypes = methodParamTypes,
			.paramNames = methodParamNames,
			.paramPassModes = methodParamPassModes,
		};

		structInfo.methodInfos.push(methodInfo);
	}
	return type_ok(nullType);
}

fn StructLayoutResult SemanticAnalyzer.check_fields_are_defined(SemanticAnalyzer* this, Decl* decl)
{
	foreach (&field : decl.structDecl.fields)
	{
		TypeResult fieldTypeResult = this.create_type_from_ast(&field.type);
		if (fieldTypeResult.hadError)
		{
			return StructLayoutResult.ERROR;
		}

		TypeInfo fieldType = fieldTypeResult.value;
		if (fieldType.type == ValueType.ARR_INLINE) fieldType = fieldType.element_type();
		if (fieldType.type == ValueType.STRUCT)
		{
			int fieldStructIndex                = fieldType.structTypeIndex;
			CompStructTypeInfo* fieldStructInfo = &globals::structTypes[fieldStructIndex];

			if (!fieldStructInfo.isDefined)
			{
				return StructLayoutResult.DEFER;
			}
		}
	}
	return StructLayoutResult.OK;
}

fn bool SemanticAnalyzer.is_expression_readonly(SemanticAnalyzer* this, ExprIdx exprIdx)
{
	Expr* expr = &this.ast.expressions[exprIdx];
	// Is it a field/method?
	if (expr.kind == ExprKind.MEMBER)
	{
		TypeInfo baseType = this.symbolTable.get_expression_type(expr.member.base);
		// Is it one of the readonly .length and .capacity? if so return true
		if (baseType.is_array())
		{
			String memberName = this.ast.names[expr.member.memberIdx].text();
			if (memberName == "length" || memberName == "capacity")
			{
				return true;
			}
		}
	}
	return false;
}

macro SymbolIdx SemanticAnalyzer.symbols_len(SemanticAnalyzer* this)
{
	assert(this.symbolTable.symbols.len() < int::max);
	return (SymbolIdx)this.symbolTable.symbols.len();
}

macro make_type(ValueType valueType)
{
	return common::make_type_runtime(valueType);
}


macro is_numeric_type(TypeInfo type)
{
	return common::is_numeric_type(type);
}

