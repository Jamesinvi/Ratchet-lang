module globals;
import compiler;
import common;
import main;
import std::collections::list;
import std::collections::map;

alias CompilationContext = main::CompilationContext;

bool globalsInitialized = false;
DynamicArenaAllocator compAllocator;     // Freed after compilation finishes unless in debug mode
DynamicArenaAllocator typeInfoAllocator; // Kept at runtime until type registry is disposed before shutdown
DynamicArenaAllocator runtimeAllocator;  // Kept at runtime until program finishes

CompilationContext compilationCtx;
List{Token} tokens;
StringInterner internedSourceStrings;

// Runtime metadata owns its strings beyond the compilation lifetime.
StringInterner typeInfoStrings;

// Runtime layouts are addressed by the type index assigned to each struct declaration.
List{CompStructTypeInfo} structTypes;


fn void initialize_globals()
{
	if (globalsInitialized)
	{
		return;
	}
	compAllocator = { };
	typeInfoAllocator = { };
	runtimeAllocator = { };
	internedSourceStrings = { };
	typeInfoStrings = { };
	compAllocator.init(mem, 64 * 1024);
	runtimeAllocator.init(mem, 32 * 1024);
	typeInfoAllocator.init(mem, 32 * 1024);
	internedSourceStrings.init(&globals::compAllocator, 512);
	typeInfoStrings.init(&globals::typeInfoAllocator, 512);
	structTypes.init(&globals::typeInfoAllocator, 64);
	compilationCtx = { };
	globalsInitialized = true;
}

fn void cleanup_globals()
{
	compAllocator.free();
	runtimeAllocator.free();
	typeInfoAllocator.free();
	compilationCtx = { };
	tokens = { };
	structTypes = { };
	internedSourceStrings = { };
	typeInfoStrings = { };
	globalsInitialized = false;
}

fn void cleanup_compilation_only_data()
{
	compAllocator.free();
	compilationCtx.ast = { };
	compilationCtx.moduleNamesToIds = { };
	compilationCtx.symbolTable = { };
	compilationCtx.analysisErrors = { };
	tokens = { };
	internedSourceStrings = { };
}


fn void print_struct_types()
{
	foreach (&structInfo : structTypes)
	{
		structInfo.print();
	}
}

