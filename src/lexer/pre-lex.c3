module lexer;
import common;
import globals;
import log;
import debug;
import std::collections::list;
import std::collections::map;
import std::io::file;
import std::io::path;
import std::core::string;

excuse INVALID_MODULE_DEFINITION;

const String STDLIBPATH = "../../stdlib/";

const DiscoveredFile[] STDLIB = {
	{ .path = "std/string.ratc", .contents = $embed(STDLIBPATH +++ "string.ratc") },
	{ .path = "std/math.ratc", .contents = $embed(STDLIBPATH +++ "math.ratc") },
};
struct DiscoveredFile
{
	String path;
	String contents;
}

struct DiscoveryContext
{
	HashMap{String, List{DiscoveredFile}} modulesToFiles;
	int totalFileCount;
}


fn ProgramSource? create_program_source(String pathString, HashMap{String, ModuleID}* moduleNamesToIds)
{
	ProgramSource result;
	@pool()
	{
		DiscoveryContext discovered;
		discovered.modulesToFiles.tinit();

		Path path = pathString.to_tpath()!;
		if (path::is_file(path))
		{
			bool aborted = open_file_read_header(path, false, &discovered)!;
		}
		else if (path::is_dir(path))
		{
			// traverse recursively walks into a folder, gives me a callback for every file. thanks c3
			io::path::traverse(path, (TraverseCallback)&open_file_read_header, &discovered)!;
		}

		foreach (stdLibSrc : STDLIB)
		{
			add_file_to_discovery(stdLibSrc.contents, stdLibSrc.path, &discovered)!;
		}

		populate_program_source(&result, &discovered, moduleNamesToIds);
	};
	return result;
}

fn bool? open_file_read_header(String path, bool isDir, any data)
{
	if (isDir) return false;
	if (!path.ends_with(".ratc")) return false;

	String contents;
	contents = (String)file::load_temp(path)!;
	DiscoveryContext* ctx = anycast(data, DiscoveryContext)!;
	add_file_to_discovery(contents, path.tcopy(), ctx)!;
	return false;
}

fn void? add_file_to_discovery(String contents, String path, DiscoveryContext* ctx)
{
	String firstLine = contents;
	if (try i = contents.index_of("\n")) firstLine = contents[:i];
	if (firstLine.ends_with("\r")) firstLine = firstLine[:firstLine.len - 1];

	String moduleName = parse_module_line(firstLine)!;
	ctx.totalFileCount++;
	// Note: here we copy the path because we "path" will get de-allocated from traverse automatically.
	DiscoveredFile source                = { .path = path, .contents = contents };
	List{DiscoveredFile}*? filesInModule = ctx.modulesToFiles.get_ref(moduleName);
	if (catch err = filesInModule)
	{
		List{DiscoveredFile} files;
		files.tinit();
		files.push(source);
		ctx.modulesToFiles.set(moduleName, files);
	}
	else
	{
		filesInModule.push(source);
	}
}

fn String? parse_module_line(String line)
{
	if (!line.starts_with("module ")) return INVALID_MODULE_DEFINITION~;
	if (!line.ends_with(";")) return INVALID_MODULE_DEFINITION~;

	// example:
	// 				module nameOfModule;
	// 				 	   ^..........^
	// should return	   nameOfModule
	String moduleName = line["module ".len..line.len - 2];
	return moduleName;
}

fn void populate_program_source(ProgramSource* result, DiscoveryContext* discovered, HashMap{String, ModuleID}* moduleNamesToIds)
{
	result.modules = alloc::new_array(&globals::compAllocator, ModuleInfo, discovered.modulesToFiles.len());
	result.files = alloc::new_array(&globals::compAllocator, RatchetFile, discovered.totalFileCount);

	int moduleCounter   = 0;
	int allFilesCounter = 0;

	// Key is the module name.
	// Value is the list of files in the module
	foreach (kvp : discovered.modulesToFiles.iter())
	{
		// Create module
		FileID[] fileIdArray = alloc::new_array(&globals::compAllocator, FileID, kvp.value.len());
		ModuleInfo moduleInfo = {
			.name = globals::internedSourceStrings.get_or_intern(kvp.key),
			.fileIds = fileIdArray,
		};
		int fileLocalCounter = 0;
		// Create file entries for all values in the list
		foreach (source : kvp.value)
		{
			RatchetFile fileInfo = {
				.fileName = globals::internedSourceStrings.get_or_intern(source.path),
				.fileContents = globals::internedSourceStrings.get_or_intern(source.contents),
				.moduleId = moduleCounter,
			};
			// link the module to the respective files
			result.files[allFilesCounter] = fileInfo;
			moduleInfo.fileIds[fileLocalCounter] = allFilesCounter;
			allFilesCounter++;
			fileLocalCounter++;
		}
		result.modules[moduleCounter] = moduleInfo;
		moduleNamesToIds.set(moduleInfo.name.text(), moduleCounter);
		moduleCounter++;
	}
}
