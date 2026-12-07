module lib;
import main;
import std::core::string;
import compiler::analyzer;
import globals;

fn int ratchet_compile_file(ZString path) @export("ratchet_compile_file")
{
	main::CompilationResult result = main::compile_program(path.str_view());
	return (int)result.outcome;
}

fn ZString ratchet_get_last_err() @export("ratchet_get_last_error")
{
	main::CompilationContext* ctx = &globals::compilationCtx;

	if (ctx.hadParseError)
	{
		return "parse error (specific query not available yet)\0";
	}

	if (ctx.analysisErrors.len() > 0)
	{
		TypeResult err = ctx.analysisErrors[ctx.analysisErrors.len() - 1];

		String filename = err.errSpan.fileName.text().file_basename(&globals::compAllocator)!!;
		String errKind  = err.errKind.asStr;
		int line        = err.errSpan.line;

		switch (err.errKind)
		{
			case ErrorKind.NOT_INDEXABLE:           return (ZString)string::format(&globals::compAllocator, "Type error at '%s' line %s: %s %s; expected an array", filename, line, errKind, err.value.type);
			case ErrorKind.UNDECLARED_NAME:         nextcase;
			case ErrorKind.AMBIGUOUS_NAME:          nextcase;
			case ErrorKind.SYMBOL_ALREADY_DECLARED: nextcase;
			case ErrorKind.UNKNOWN_MODULE:          nextcase;
			case ErrorKind.INVALID_METHOD_RECEIVER: return (ZString)string::format(&globals::compAllocator, "Error at '%s' line %s: %s", filename, err.errSpan.line, err.errKind.asStr);
			default:                                return (ZString)string::format(&globals::compAllocator, "Error. %s in '%s' at line %s: expected %s, got %s", filename, err.errKind.asStr, err.errSpan.line, err.expected.type, err.value.type);
		}
	}

	if (ctx.hadMirError)
	{
		return "lowering to mir error (specific query not available yet)\0";
	}
	return "\0";
}

fn void ratchet_cleanup() @export("ratchet_cleanup")
{
	main::cleanup();
}
