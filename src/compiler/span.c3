module compiler;
import common;

struct Span
{
	InternedString fileName;
	ModuleID moduleId;
	int line;
}

