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

alias DiscoveryContext = HashMap{String, List{String}};

fn ProgramSource? create_program_source(String pathString, HashMap{String, ModuleID}* moduleNamesToIds)
{
	ProgramSource result;
	@pool()
	{
		DiscoveryContext discovered;
		discovered.tinit();

		Path path    = pathString.to_tpath()!;
		sz fileCount = path::is_file(path) ? 1 : path::ls(tmem, path, true, false, "*.ratc", true).len()!;
		result.files = alloc::new_array(&globals::compAllocator, RatchetFile, fileCount);
		if (path::is_file(path))
		{
			bool aborted = open_file_read_header(path, false, &discovered)!;
		}
		else if (path::is_dir(path))
		{
			// traverse recursively walks into a folder, gives me a callback for every file. thanks c3
			io::path::traverse(
				path,
				(TraverseCallback)&open_file_read_header,
				&discovered,
			)!;
		}

		populate_program_source(&result, &discovered, moduleNamesToIds);
	};
	return result;
}

fn bool? open_file_read_header(String path, bool isDir, any data)
{
	if (isDir) return false;
	File filePath                = file::open(path, "r")!;
	String firstLine             = io::readline(tmem, &filePath)!;
	String moduleName            = parse_module_line(firstLine)!;
	DiscoveryContext* ctx        = anycast(data, DiscoveryContext)!;
	List{String}*? filesInModule = ctx.get_ref(moduleName);
	if (catch err = filesInModule)
	{
		ctx.set(moduleName, { });
		ctx.get_ref(moduleName)!!.tinit();
		ctx.get_ref(moduleName).push(path.tcopy())!!;
	}
	else
	{
		filesInModule.push(path.tcopy());
	}

	filePath.close();
	return false;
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
	result.modules = alloc::new_array(&globals::compAllocator, ModuleInfo, discovered.len());

	int moduleCounter   = 0;
	int allFilesCounter = 0;

	// Key is the module name.
	// Value is the list of files in the module
	foreach (kvp : discovered.iter())
	{
		// Create module
		FileID[] fileIdArray = alloc::new_array(&globals::compAllocator, FileID, kvp.value.len());
		ModuleInfo moduleInfo = {
			.name = globals::internedSourceStrings.get_or_intern(kvp.key),
			.fileIds = fileIdArray,
		};
		int fileLocalCounter = 0;
		// Create file entries for all values in the list
		foreach (fileName : kvp.value)
		{
			String fileContents = (String)file::load_temp(fileName)!!;
			RatchetFile fileInfo = {
				.fileName = globals::internedSourceStrings.get_or_intern(fileName),
				.fileContents = globals::internedSourceStrings.get_or_intern(fileContents),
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

