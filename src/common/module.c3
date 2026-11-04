module common;
import log;
import std::collections::list;
import debug;

alias ModuleID = int;
alias FileID = int;

struct ModuleSymbolKey
{
	ModuleID moduleId;
	InternedString name;
}

fn uint ModuleSymbolKey.hash(ModuleSymbolKey* this)
{
	uptr[3] key = { (uptr)this.moduleId, (uptr)this.name.id, (uptr)this.name.owner };
	return key.hash();
}

fn bool ModuleSymbolKey.equals(ModuleSymbolKey* this, ModuleSymbolKey other) @operator(==)
{
	return this.moduleId == other.moduleId && this.name == other.name;
}

struct ModuleInfo
{
	InternedString name;
	FileID[] fileIds;
}

struct RatchetFile
{
	InternedString fileName;
	InternedString fileContents;
	ModuleID moduleId;
}


struct ProgramSource
{
	RatchetFile[] files;
	ModuleInfo[] modules;
}


fn void print_modules(ProgramSource* source)
{
	log::logn("modules: %s", source.modules.len);
	foreach (&mod : source.modules)
	{
		log::log("module { \"%s\" [", mod.name.text());
		foreach (fileID : mod.fileIds)
		{
			log::log("%s, ", source.files[fileID].fileName.text());
		}
		log::logn("] }, ");
	}
}

