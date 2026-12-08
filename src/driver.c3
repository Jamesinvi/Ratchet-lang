module main;

import lexer;
import runtime;
import compiler;
import common;
import debug;
import vm;
import log;
import globals;
import libc;
import std::collections;
import std::io::file;
import std::time;

alias Lexer = lexer::Lexer;
alias Parser = parser::Parser;
alias ctx = globals::compilationCtx;

const PRINT_COMP_PIPELINE       = false;
const KEEP_DEBUG_DATA_IN_MEMORY = false;

enum CompilationOutcome : int
{
	NO_ERROR,
	MODULE_ERROR,
	PARSE_ERROR,
	ANALYSIS_ERROR,
	MIR_ERROR,
	BYTECODE_ERROR,
}

struct CompilationResult
{
	CompilationOutcome outcome;
	BCProgram compiledProgram;
}

struct CompilationContext
{
	ProgramAst ast;
	SymbolTable symbolTable;
	MirProgram mirProgram;
	BCProgram bcProgram;
	ProgramSource source;


	HashMap{String, ModuleID} moduleNamesToIds;
	List{TypeResult} analysisErrors;
	bool hadParseError;
	bool hadMirError;
	bool hadBytecodeError;
}

fn CompilationResult compile_program(String path, bool silent = false)
{
	CompilationResult result;
	Time preCompTimestamp = std::time::now();
	globals::initialize_globals();
	ctx.moduleNamesToIds = { };
	ctx.moduleNamesToIds.init(&globals::compAllocator);
	ProgramSource? source = lexer::create_program_source(path, &ctx.moduleNamesToIds);
	if (catch err = source)
	{
		// Print the error
		log::errlogn("Error resolving modules %s: %s", path, err);
		// We return, so that below 'file' will be unwrapped.
		result.outcome = CompilationOutcome.MODULE_ERROR;
		return result;
	}
	ctx.source = source;
	debug::@print_modules(&ctx.source);
	globals::tokens = lexer::run_lexer(&ctx, &globals::compAllocator);

	// ------------ Parse, AST ------------
	ProgramAst? parseResult = parser::run_parser(globals::tokens, &ctx, &globals::compAllocator);
	if (catch err = parseResult)
	{
		log::errlogn("Parse error");
		ctx.hadParseError = true;
		result.outcome = CompilationOutcome.PARSE_ERROR;
		return result;
	}
	ctx.ast = parseResult;
	if (PRINT_COMP_PIPELINE)
	{
		ctx.ast.print();
	}
	// ------------ Analyze, Type-Check --
	List{TypeResult} analyzerErrors = compiler::analyzer::analyze(&ctx, &globals::compAllocator);
	ctx.analysisErrors = analyzerErrors;
	foreach (&err : analyzerErrors)
	{
		err.print_as_err();
	}

	if (PRINT_COMP_PIPELINE)
	{
		globals::print_struct_types();
	}

	if (analyzerErrors.len() > 0)
	{
		result.outcome = CompilationOutcome.ANALYSIS_ERROR;
		return result;
	}

	defer report_compilation_time(preCompTimestamp, silent);


	// ------------ Lower, MIR -----------
	MirProgram? mirProgram = compiler::mir::generate_mir(&ctx.ast, &ctx.symbolTable, &globals::compAllocator);
	if (catch err = mirProgram)
	{
		log::errlogn("Mir generation error");
		ctx.hadMirError = true;
		result.outcome = CompilationOutcome.MIR_ERROR;
		return result;
	}
	ctx.mirProgram = mirProgram;

	if (PRINT_COMP_PIPELINE)
	{
		mirProgram.print(&ctx.ast, &ctx.symbolTable);
	}

	// ------------ Lower, Bytecode -----------
	BCProgram? bcProgram = compiler::bytecode::generate_bytecode(&ctx.ast, &ctx.symbolTable, &ctx.mirProgram, &globals::runtimeAllocator);
	if (catch err = bcProgram)
	{
		log::errlogn("Bytecode generation error");
		ctx.hadBytecodeError = true;
		result.outcome = CompilationOutcome.BYTECODE_ERROR;
		return result;
	}

	if (PRINT_COMP_PIPELINE)
	{
		bcProgram.print();
	}
	ctx.bcProgram = bcProgram;
	result.compiledProgram = bcProgram;
	result.outcome = CompilationOutcome.NO_ERROR;
	return result;
}

fn void cleanup()
{
	globals::cleanup_globals();
}

fn void report_compilation_time(Time timeAtStart, bool silent = false)
{
	NanoDuration durationNano = (timeAtStart - std::time::now()).to_nano();
	if (!silent)
	{
		log::log("Compilation took: ");
		log::logn("%s", durationNano);
	}
}
