package build

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"

// The code a project runs besides the engine is built into libraries of its
// own against the declarations of the engine, the way the engine's libraries
// are (declare.odin): one per part of each active plugin, of the engine or of
// the project, and one for each of the project's game/ and editor/, in
// <project>/.mirai/plugins/lib, with their stages and declarations under
// plugins/<mode>/, one set per optimization so that going from one to the
// other builds nothing. The library of the project compiles only the
// generated world against those declarations. A library is named by what is
// compiled against it and its exports call through tables (Declare_Desc.slots),
// so a change inside the procedures of the game compiles the game alone,
// nothing links again, and a program that runs the library takes the new one
// in place (host.plugin_libraries_take).
// A part is compiled again when its sources, the declarations it compiles
// against (the engine's and those of the parts it depends on), the compiler
// or the flags change. The game that ships compiles every plugin from its
// sources.

Plugin_Library :: struct {
	name:    string,   // of the plugin; game or editor for those folders of the project
	part:    project.Plugin_Part,
	project: bool,     // of the project, in the collection project; otherwise of an engine plugin, in plugins
	root:    string,   // what its packages are relative to: <engine>/plugins, or the project
	path:    string,   // the folder of the part, relative to root and to its collection: animation/runtime, game
	packages:[]string, // its packages, same: the part and every folder under it with sources (physics/runtime/sim)
	needs:   []string, // the packages of the engine plugins it compiles against
	project_needs:[]string, // and those of the project
	family:  string,   // plugin-<plugin>-<part>-<mode>, project-<...>-<mode>: what every build of the part shares
	file:    string,   // the name of the library without its prefix and suffix: its family and its hash (plugin_library_name)
	library: string,   // what it builds
	linked:  string,   // what links against it: the library, or its import library on Windows
	stage:   string,   // the copy it is built from, beside the declarations so their relative paths stand
	stamp:   string,
	build:   u64,      // what its objects are compiled from (plugin_library_hashes), which the library exports (project.LIBRARY_BUILD)
}

@(private)
PLUGIN_ENTRY :: "__plugin"

// The runtime of Odin keeps the cleaners of thread-local memory in an array
// of eight that is a weak symbol: the dynamic loader makes one of it for
// every library of the process, and each library with core:os takes a slot
// when it loads. The libraries of plugins and of the project keep their own,
// so that any number of them load (and the project reloads).
@(private)
LIBRARY_OWN_RUNTIME :: "-Wl,-Bsymbolic" when ODIN_OS==.Linux else "-Wl,-unexported_symbol,*thread_local_cleaners" when ODIN_OS==.Darwin else ""

// The folder of the optimization the libraries of a project are built with.
plugins_mode :: proc(p:^project.Project,dev:bool) -> string {
	names:=[project.Optimization]string{.Minimal="minimal",.None="none",.Size="size",.Speed="speed",.Aggressive="aggressive"}
	return dev?"minimal":names[p.manifest.build.optimization]
}

// <project>/.mirai/plugins/<mode>: the stages, the declarations and the stamps of an optimization.
plugins_folder :: proc(root,mode:string,allocator:=context.allocator) -> string {
	return project.path(project.folder_path(root,.Generated,context.temp_allocator),"plugins",mode,allocator=allocator)
}

// The libraries of every optimization, which the library of the project finds there
// (host.project_library_load on Windows; the rpath elsewhere).
plugins_libraries_folder :: proc(root:string,allocator:=context.allocator) -> string {
	return project.path(project.folder_path(root,.Generated,context.temp_allocator),project.PLUGIN_LIBRARIES,allocator=allocator)
}

// The collection "plugins" of the libraries of a project: the declarations of the engine plugins.
plugins_decl :: proc(root,mode:string,allocator:=context.allocator) -> string {
	return project.path(plugins_folder(root,mode,context.temp_allocator),"decl",allocator=allocator)
}

// The collection "project" of the library of a project: the declarations of its own code.
project_decl :: proc(root,mode:string,allocator:=context.allocator) -> string {
	return project.path(plugins_folder(root,mode,context.temp_allocator),"decl-project",allocator=allocator)
}

// The libraries the library of the project links, in the order they build:
// those of the engine plugins, then those of the project, each with its
// runtime parts as the plugins are ordered (dependencies first) and then its
// editor parts; game/ after the runtime parts of the project and editor/ last.
plugin_libraries :: proc(p:^project.Project,dev:bool,allocator:=context.allocator,parsed:^Parsed=nil) -> []Plugin_Library {
	if p.engine_root=="" {return nil}
	list:=make([dynamic]Plugin_Library,allocator)
	parts,folders:=project.PART_NAMES,project.FOLDER_NAMES
	mode:=plugins_mode(p,dev)
	folder:=plugins_folder(p.root,mode,context.temp_allocator)
	add :: proc(list:^[dynamic]Plugin_Library,lib:Plugin_Library,packages:[]string,id,mode,folder:string,allocator:=context.allocator) {
		lib:=lib
		if len(packages)==0 {return}
		lib.packages=packages
		lib.family=fmt.aprintf("%s%s-%s",lib.project?"":"plugin-",id,mode,allocator=allocator)
		lib.stage=project.path(folder,fmt.tprintf("stage-%s",id),allocator=allocator)
		lib.stamp=project.path(folder,fmt.tprintf("%s.stamp",id),allocator=allocator)
		append(list,lib)
	}
	listed:=Parts_Listed{packages=make(map[Part_Key][]string,context.temp_allocator),visited=make(map[int]bool,context.temp_allocator),allocator=allocator}
	for origin in ([2]project.Origin{.Engine,.Project}) {
		for part in ([2]project.Plugin_Part{.Runtime,.Editor}) {
			for index in p.active {
				plugin:=&p.plugins[index]
				if plugin.origin!=origin || part not_in plugin.manifest.parts {continue}
				name:=strings.clone(base.text_get(plugin.manifest.name[:]),allocator)
				root,path:=part_path(p,plugin,part,allocator)
				needs,project_needs:=make([dynamic]string,allocator),make([dynamic]string,allocator)
				clear(&listed.visited)
				plugin_needs(p,index,part,&needs,&project_needs,&listed,allocator)
				id:=fmt.tprintf("%s%s-%s",origin==.Project?"project-":"",name,parts[part])
				add(&list,{name=name,part=part,project=origin==.Project,root=root,path=path,needs=needs[:],project_needs=project_needs[:]},part_packages_listed(p,index,part,&listed),id,mode,folder,allocator)
			}
			if origin==.Engine {continue}
			top:=folders[.Game if part==.Runtime else .Editor]
			packages:=make([dynamic]string,allocator)
			part_packages(p.root,top,&packages,allocator)
			if len(packages)==0 {continue}
			// Only the project's editor can import game/, through any of its packages.
			needs,project_needs:=make([dynamic]string,allocator),make([dynamic]string,allocator)
			for before in list {
				if before.part==.Editor && part==.Runtime {continue}
				if before.project && before.path==folders[.Game] && !editor_imports_game(p.root,packages[:],parsed) {continue}
				append(before.project?&project_needs:&needs,..before.packages)
			}
			add(&list,{name=top,part=part,project=true,root=p.root,path=top,needs=needs[:],project_needs=project_needs[:]},packages[:],fmt.tprintf("project-%s",top),mode,folder,allocator)
		}
	}
	return list[:]
}

// The libraries a build of the project makes and links. In dev, the engine
// plugins nobody is editing go into one library per part, a group: every
// runtime part in one and every editor part in another. The hot plugins,
// those that depend on them and those of the project keep a library per
// part, so that an edit compiles its part alone and links what depends on it
// again. A group is never swapped: an edit inside it makes that plugin hot
// and the group builds once without it (plugins_seen says when it goes back).
// seen: what to keep for the next build (plugins_seen_write); nil outside dev.
plugin_libraries_built :: proc(p:^project.Project,dev:bool,allocator:=context.allocator,parsed:^Parsed=nil) -> (libraries:[]Plugin_Library,seen:[]Plugin_Seen) {
	list:=plugin_libraries(p,dev,allocator,parsed)
	if !dev || len(list)==0 {return list,nil}
	seen=plugins_seen(p,list,plugins_seen_read(p.root,plugins_mode(p,dev),context.temp_allocator),allocator)
	hot:=make([dynamic]string,context.temp_allocator)
	for s in seen {
		if s.hot {append(&hot,s.name)}
	}
	return plugins_group(p,list,hot[:],allocator),seen
}

// What a build saw of the sources of an active engine plugin (its non-test
// Odin files): the listing of its folders, which tells cheaply that they
// stand, and their content, which tells whether they changed.
Plugin_Seen :: struct {
	name:            string,
	listing,content: u64,
	hot:             bool,
}

// Which plugins are hot, from what the last build saw (before) and the
// sources now. Whatever the files are versioned with: a plugin whose content
// changed since the last build is hot; while every plugin that changes is
// already hot, the hot ones stay so (also one whose edit was undone); when
// one outside them changes, the hot ones become those that changed in this
// build, and the others go back into the group as it builds without the new
// one. What depends on a hot plugin is hot too (plugins_hot). Without a last
// build, none is. Ordered as p.active.
plugins_seen :: proc(p:^project.Project,list:[]Plugin_Library,before:[]Plugin_Seen,allocator:=context.allocator) -> []Plugin_Seen {
	seen:=make([dynamic]Plugin_Seen,allocator)
	was_hot,changed:=make([dynamic]string,context.temp_allocator),make([dynamic]string,context.temp_allocator)
	now:=time.to_unix_nanoseconds(time.now())
	for index in p.active {
		plugin:=&p.plugins[index]
		if plugin.origin!=.Engine {continue}
		name:=base.text_get(plugin.manifest.name[:])
		packages:=make([dynamic]string,context.temp_allocator)
		root:string
		for lib in list {
			if lib.project || lib.name!=name {continue}
			append(&packages,..lib.packages)
			root=lib.root
		}
		if len(packages)==0 {continue}
		s:=Plugin_Seen{name=strings.clone(name,allocator),listing=base.name_hash(name)}
		for path in packages {
			listing,_:=folder_listing(project.path(root,path,allocator=context.temp_allocator),now)
			s.listing=base.hash_combine(s.listing,listing)
		}
		last:Plugin_Seen
		for b in before {
			if b.name==name {last=b;break}
		}
		if last.name!="" && last.listing==s.listing {
			s.content=last.content
		} else {
			s.content,_=fingerprint(p.engine_root,"",nil,engine_sources(root,packages[:],listed_only=true))
		}
		if last.hot {append(&was_hot,s.name)}
		if last.name!="" && last.content!=s.content {append(&changed,s.name)}
		append(&seen,s)
	}
	hot:=plugins_hot(p,plugins_hot_seeds(was_hot[:],changed[:]),context.temp_allocator)
	for &s in seen {s.hot=slice.contains(hot,s.name)}
	return seen[:]
}

// The plugins hot by their own edits (plugins_seen): those that were, while
// every plugin that changed is one of them; otherwise those that changed.
plugins_hot_seeds :: proc(was_hot,changed:[]string) -> []string {
	for name in changed {
		if !slice.contains(was_hot,name) {return changed}
	}
	return was_hot
}

// The active engine plugins that keep a library per part: the seeds and every
// one that depends on one of them, since a group cannot link against what
// links against it. Sorted.
plugins_hot :: proc(p:^project.Project,seeds:[]string,allocator:=context.allocator) -> []string {
	hot:=make([dynamic]string,allocator)
	// Dependencies come first, so a dependent finds its dependencies decided.
	for index in p.active {
		plugin:=&p.plugins[index]
		if plugin.origin!=.Engine {continue}
		name:=base.text_get(plugin.manifest.name[:])
		is_hot:=slice.contains(seeds,name)
		for &dependency in plugin.manifest.dependencies {
			is_hot||=slice.contains(hot[:],base.text_get(dependency[:]))
		}
		if is_hot {append(&hot,strings.clone(name,allocator))}
	}
	slice.sort(hot[:])
	return hot[:]
}

// Where what the last build of a mode saw of the engine plugins is kept:
// a line per plugin, "<hot> <listing> <content> <name>".
@(private)
plugins_seen_file :: proc(root,mode:string) -> string {
	return project.path(plugins_folder(root,mode,context.temp_allocator),"seen",allocator=context.temp_allocator)
}

@(private)
plugins_seen_read :: proc(root,mode:string,allocator:=context.allocator) -> []Plugin_Seen {
	data,error:=os.read_entire_file(plugins_seen_file(root,mode),allocator)
	if error!=nil {return nil}
	seen:=make([dynamic]Plugin_Seen,allocator)
	text:=string(data)
	for line in strings.split_lines_iterator(&text) {
		fields:=strings.fields(line,context.temp_allocator)
		if len(fields)!=4 {continue}
		listing,listed:=strconv.parse_u64_of_base(fields[1],16)
		content,read:=strconv.parse_u64_of_base(fields[2],16)
		if !listed || !read {continue}
		append(&seen,Plugin_Seen{name=fields[3],listing=listing,content=content,hot=fields[0]=="1"})
	}
	return seen[:]
}

@(private)
plugins_seen_write :: proc(root,mode:string,seen:[]Plugin_Seen) -> bool {
	b:=strings.builder_make(context.temp_allocator)
	for s in seen {fmt.sbprintfln(&b,"%d %x %x %s",s.hot?1:0,s.listing,s.content,s.name)}
	_,error:=write_changed(plugins_seen_file(root,mode),strings.to_string(b))
	return error==nil
}

// What names the libraries of the groups: a '-' is in the name of no plugin.
@(private)
PLUGIN_GROUP :: "plugins-group"

// The libraries of list with the parts of the engine plugins that are not hot
// in a group per part, in the order they build: the runtime group, the hot
// runtime parts, the editor group, the hot editor parts, then those of the
// project. A group has the packages of its members and what they compile
// against outside it, both sorted, so that its library is the same whatever
// order a project names its plugins in. A part alone stays as it is.
plugins_group :: proc(p:^project.Project,list:[]Plugin_Library,hot:[]string,allocator:=context.allocator) -> []Plugin_Library {
	grouped :: proc(lib:Plugin_Library,part:project.Plugin_Part,hot:[]string) -> bool {
		return !lib.project && lib.part==part && !slice.contains(hot,lib.name)
	}
	out:=make([dynamic]Plugin_Library,allocator)
	parts:=project.PART_NAMES
	for part in ([2]project.Plugin_Part{.Runtime,.Editor}) {
		members:=0
		packages:=make([dynamic]string,allocator)
		for lib in list {
			if !grouped(lib,part,hot) {continue}
			append(&packages,..lib.packages)
			members+=1
		}
		if members==1 {
			for lib in list {
				if grouped(lib,part,hot) {append(&out,lib)}
			}
		} else if members>1 {
			needs:=make([dynamic]string,allocator)
			for lib in list {
				if !grouped(lib,part,hot) {continue}
				for need in lib.needs {
					if !slice.contains(packages[:],need) && !slice.contains(needs[:],need) {append(&needs,need)}
				}
			}
			slice.sort(packages[:])
			slice.sort(needs[:])
			id:=fmt.tprintf("%s-%s",PLUGIN_GROUP,parts[part])
			mode:=plugins_mode(p,true)
			folder:=plugins_folder(p.root,mode,context.temp_allocator)
			append(&out,Plugin_Library{
				name=PLUGIN_GROUP,part=part,root=project.path(p.engine_root,"plugins",allocator=allocator),
				packages=packages[:],needs=needs[:],
				family=fmt.aprintf("plugin-%s-%s",id,mode,allocator=allocator),
				stage=project.path(folder,fmt.tprintf("stage-%s",id),allocator=allocator),
				stamp=project.path(folder,fmt.tprintf("%s.stamp",id),allocator=allocator),
			})
		}
		for lib in list {
			if !lib.project && lib.part==part && slice.contains(hot,lib.name) {append(&out,lib)}
		}
	}
	for lib in list {
		if lib.project {append(&out,lib)}
	}
	return out[:]
}

// What says which library each package is in: their families and packages.
// When it changes, packages moved between libraries, and a library that
// stands writes its declarations again, since another may have written them.
@(private)
plugins_cut :: proc(libraries:[]Plugin_Library) -> u64 {
	key:=base.name_hash("cut")
	for &lib in libraries {
		key=base.hash_combine(key,base.name_hash(lib.family))
		for path in lib.packages {key=base.hash_combine(key,base.name_hash(path))}
	}
	return key
}

// Where the cut the declarations of a mode were last written for is kept.
@(private)
plugins_cut_file :: proc(root,mode:string) -> string {
	return project.path(plugins_folder(root,mode,context.temp_allocator),"cut",allocator=context.temp_allocator)
}

@(private)
plugins_cut_read :: proc(root,mode:string) -> u64 {
	data,error:=os.read_entire_file(plugins_cut_file(root,mode),context.temp_allocator)
	if error!=nil {return 0}
	value,_:=strconv.parse_u64_of_base(string(data),16)
	return value
}

@(private)
plugins_cut_write :: proc(root,mode:string,cut:u64) -> bool {
	return os.write_entire_file(plugins_cut_file(root,mode),fmt.tprintf("%x",cut))==nil
}

// A blank import also links a package. Keep the dependency if the parse failed.
@(private="file")
editor_imports_game :: proc(root:string,packages:[]string,parsed:^Parsed) -> bool {
	a:=context.temp_allocator
	errors:=make([dynamic]string,a)
	for path in packages {
		_,files,ok:=sources_read(project.path(root,path,allocator=a),&errors,a,parsed=parsed)
		if !ok {return true}
		for file in files {
			for imp in file.imports {
				literal:=strings.trim(imp.fullpath,"\"`")
				if !strings.has_prefix(literal,"project:") {continue}
				folder,error:=os.clean_path(literal[len("project:"):],a)
				if error!=nil {return true}
				if slash:=strings.index_any(folder,"/\\");slash>=0 {folder=folder[:slash]}
				if project.path_same(folder,project.FOLDER_NAMES[.Game]) {return true}
			}
		}
	}
	return false
}

// Where the packages of a part of a plugin are: the folder they are relative
// to, and the folder of the part relative to it, as its collection names it.
@(private="file")
part_path :: proc(p:^project.Project,plugin:^project.Plugin,part:project.Plugin_Part,allocator:=context.allocator) -> (root,path:string) {
	parts:=project.PART_NAMES
	root=p.root if plugin.origin==.Project else project.path(p.engine_root,"plugins",allocator=allocator)
	return root,fmt.aprintf("%s/%s",plugin.folder[len(root)+1:],parts[part],allocator=allocator)
}

// A library is named by a hash of what is compiled against it
// (plugin_name_hash): a program that loaded one loads beside it the one built
// after it whose declarations are others, as the editor does when a build
// changes what a plugin declares, and takes in place the one with the same
// name (host.plugin_libraries_take).
plugin_library_name :: proc(root:string,lib:^Plugin_Library,hash:u64,allocator:=context.allocator) {
	libraries:=plugins_libraries_folder(root,context.temp_allocator)
	lib.file=fmt.aprintf("%s-%08x",lib.family,u32(hash~(hash>>32)),allocator=allocator)
	lib.library=project.path(libraries,project.library_file(lib.file,context.temp_allocator),allocator=allocator)
	lib.linked=project.path(libraries,plugin_stub_file(lib.file,context.temp_allocator),allocator=allocator)
}

// Names lib as the library at path, which a stamp of it names; false when that
// is not a library of its family.
@(private)
plugin_library_named :: proc(root:string,lib:^Plugin_Library,path:string,allocator:=context.allocator) -> bool {
	file:=strings.trim_suffix(strings.trim_prefix(os.base(path),project.LIBRARY_PREFIX),project.LIBRARY_SUFFIX)
	if len(file)!=len(lib.family)+9 || !strings.has_prefix(file,lib.family) || file[len(lib.family)]!='-' {return false}
	hash,parsed:=strconv.parse_u64_of_base(file[len(lib.family)+1:],16)
	if !parsed {return false}
	plugin_library_name(root,lib,hash,allocator)
	return true
}

// The hash a library is named by: named (plugin_library_hashes) and what its
// packages declare, so that a change inside its procedures keeps the name and
// nothing that links against it links again. A library that keeps what a
// newer build of it would not have (a C library, a variable) is never taken
// in place: it is named by everything it is built from, hash, and loads
// beside the one before.
@(private)
plugin_name_hash :: proc(named,hash:u64,changed:Declare_Changed) -> u64 {
	return hash if changed.pinned!="" else base.hash_combine(named,changed.declared)
}

// Declares a library (plugin_library_prepare) and names it by what it
// declares: under the name it had when that stands, else again under the new one.
@(private)
plugin_library_declare :: proc(root:string,lib:^Plugin_Library,defines:[]string,named,hash:u64,parsed:^Parsed=nil,allocator:=context.allocator) -> []string {
	errors,changed:=plugin_library_prepare(lib,defines,parsed)
	if len(errors)>0 {return errors}
	file:=lib.file
	plugin_library_name(root,lib,plugin_name_hash(named,hash,changed),allocator)
	if lib.file==file {return nil}
	errors,_=plugin_library_prepare(lib,defines,parsed)
	return errors
}

// Removes the libraries of the family of lib that are not lib: those of
// sources that changed. One a program has loaded stays until a later build.
plugin_library_retire :: proc(root:string,lib:^Plugin_Library) {
	entries,error:=os.read_all_directory_by_path(plugins_libraries_folder(root,context.temp_allocator),context.temp_allocator)
	if error!=nil {return}
	family:=strings.concatenate({project.LIBRARY_PREFIX,lib.family,"-"},context.temp_allocator)
	current:=strings.concatenate({project.LIBRARY_PREFIX,lib.file,"."},context.temp_allocator)
	for entry in entries {
		if !strings.has_prefix(entry.name,family) || strings.has_prefix(entry.name,current) {continue}
		_=os.remove(entry.fullpath)
	}
}

// Removes the libraries of engine plugins of a mode whose family is none of
// libraries: those of parts that went into a group or of plugins no longer
// active. One a program has loaded stays where the system keeps it.
plugin_families_retire :: proc(root,mode:string,libraries:[]Plugin_Library) {
	entries,error:=os.read_all_directory_by_path(plugins_libraries_folder(root,context.temp_allocator),context.temp_allocator)
	if error!=nil {return}
	outer: for entry in entries {
		name:=entry.name
		if !strings.has_prefix(name,project.LIBRARY_PREFIX) {continue}
		name=name[len(project.LIBRARY_PREFIX):]
		dot:=strings.index_byte(name,'.')
		if dot<0 {continue}
		dash:=strings.last_index_byte(name[:dot],'-')
		if dash<0 || dot-dash!=9 {continue}
		family:=name[:dash]
		if !strings.has_prefix(family,"plugin-") || !strings.has_suffix(family,strings.concatenate({"-",mode},context.temp_allocator)) {continue}
		for &lib in libraries {
			if lib.family==family {continue outer}
		}
		_=os.remove(entry.fullpath)
	}
}

// The packages of a part, relative to the plugins folder: the folder of the
// part and every folder under it with sources besides tests, as the generator
// finds them. They all go into the library of the part.
@(private)
part_packages :: proc(plugins,path:string,packages:^[dynamic]string,allocator:=context.allocator) {
	folder:=project.path(plugins,path,allocator=context.temp_allocator)
	entries,error:=base.source_list(folder,context.temp_allocator)
	if error!=nil {return}
	slice.sort_by(entries,proc(a,b:base.Folder_Entry) -> bool {return a.name<b.name})
	for entry in entries {
		if entry.kind==.File && strings.has_suffix(entry.name,".odin") && !strings.has_suffix(entry.name,"_test.odin") {
			append(packages,strings.clone(path,allocator))
			break
		}
	}
	for entry in entries {
		if entry.kind!=.Folder || entry.name=="testdata" {continue}
		part_packages(plugins,fmt.tprintf("%s/%s",path,entry.name),packages,allocator)
	}
}

// A part of a plugin: its index in the project's plugins and the part.
@(private="file")
Part_Key :: struct {plugin:int,part:project.Plugin_Part}

// What plugin_libraries has found of the parts of the plugins: the packages of
// each, listed once (part_packages) in allocator, and the plugins the needs of
// one part went through (plugin_needs).
@(private="file")
Parts_Listed :: struct {
	packages:map[Part_Key][]string,
	visited:map[int]bool,
	allocator:runtime.Allocator,
}

@(private="file")
part_packages_listed :: proc(p:^project.Project,index:int,part:project.Plugin_Part,listed:^Parts_Listed) -> []string {
	key:=Part_Key{index,part}
	if found,ok:=listed.packages[key];ok {return found}
	root,path:=part_path(p,&p.plugins[index],part,context.temp_allocator)
	found:=make([dynamic]string,listed.allocator)
	part_packages(root,path,&found,listed.allocator)
	listed.packages[key]=found[:]
	return found[:]
}

// What a part may import: the runtime of its own plugin from its editor, and
// the parts of the active plugins it depends on, with theirs, each with all
// its packages: those of engine plugins in needs, those of the project's in project_needs.
// A plugin the dependencies reach twice adds nothing the second time.
@(private="file")
plugin_needs :: proc(p:^project.Project,index:int,part:project.Plugin_Part,needs,project_needs:^[dynamic]string,listed:^Parts_Listed,allocator:=context.allocator) {
	if listed.visited[index] {return}
	listed.visited[index]=true
	plugin:=&p.plugins[index]
	add :: proc(p:^project.Project,index:int,part:project.Plugin_Part,needs,project_needs:^[dynamic]string,listed:^Parts_Listed,allocator:=context.allocator) {
		list:=project_needs if p.plugins[index].origin==.Project else needs
		for package_path in part_packages_listed(p,index,part,listed) {
			if !slice.contains(list[:],package_path) {append(list,strings.clone(package_path,allocator))}
		}
	}
	if part==.Editor && .Runtime in plugin.manifest.parts {add(p,index,.Runtime,needs,project_needs,listed,allocator)}
	for &dependency in plugin.manifest.dependencies {
		wanted:=base.text_get(dependency[:])
		if wanted=="" {continue}
		for at in p.active {
			other:=&p.plugins[at]
			if base.text_get(other.manifest.name[:])!=wanted {continue}
			if .Runtime in other.manifest.parts {add(p,at,.Runtime,needs,project_needs,listed,allocator)}
			if part==.Editor && .Editor in other.manifest.parts {add(p,at,.Editor,needs,project_needs,listed,allocator)}
			plugin_needs(p,at,part,needs,project_needs,listed,allocator)
		}
	}
}

// The flags of a plugin library besides its collections and its output: the
// optimization and the defines of the project's libraries.
@(private)
plugin_flags :: proc(p:^project.Project,dev:bool,allocator:=context.allocator) -> []string {
	flags:=make([dynamic]string,allocator)
	append(&flags,"-build-mode:dll",fmt.aprintf("-custom-attribute:%s",CUSTOM_ATTRIBUTES,allocator=allocator))
	library_optimization_append(&flags,p,dev)
	for define in manifest_defines(&p.manifest,context.temp_allocator) {append(&flags,fmt.aprintf("-define:%s",define,allocator=allocator))}
	path_flags(&flags,{p.engine_root,p.root},allocator)
	platform_flags(p.engine_root,&flags,false,allocator)
	environment_flags(&flags,allocator)
	return flags[:]
}

// The folder of the stage of a library, the stages and declarations of its
// optimization, and the declarations of its own collection there.
@(private="file")
plugin_folder_of :: proc(lib:^Plugin_Library) -> (folder,decl:string) {
	folder=lib.stage[:strings.last_index_byte(lib.stage,'/')]
	return folder,project.path(folder,"decl-project" if lib.project else "decl",allocator=context.temp_allocator)
}

// The collection of a library, which the link names of its exports start with.
@(private)
plugin_collection :: proc(lib:^Plugin_Library) -> string {return "project" if lib.project else "plugins"}

// What a library is built from: its sources, the declarations its parsed
// sources name of the engine and of the plugins it compiles against (by the
// hashes of the index, each of a declaration and of what it reaches:
// declared.odin), the compiler and the flags. A change of a declaration builds
// again the parts that name it or something that reaches it, and nothing
// else. The mode of the engine counts: its libraries, which the part links
// against, are others in each. Nothing of it names the project: with the same
// flags, every project of an engine shares its libraries through the cache,
// and those a package of the engine brings. compile is what its objects are
// compiled from; hash adds the names of the plugin libraries it links
// against, which its link names: one whose hash moves and whose compile does
// not is linked again (relink.odin). named: all of it but its own sources,
// which with what it declares names the library (plugin_name_hash).
// libraries: those of the project, named up to index.
@(private)
plugin_library_hashes :: proc(p:^project.Project,libraries:[]Plugin_Library,index:int,compiler:string,flags:[]string,engine:Engine_Paths,declared:Declared,parsed:^Parsed=nil) -> (hash,compile,named:u64) {
	lib:=&libraries[index]
	collection:=plugin_collection(lib)
	skip:=make([]string,len(lib.packages),context.temp_allocator)
	for path,at in lib.packages {skip[at]=fmt.tprintf("%s:%s",collection,path)}
	// Unchanged listings of its folders give what its sources name without reading them.
	now:=time.to_unix_nanoseconds(time.now())
	key:=program_identity()
	settled:=true
	for path in lib.packages {
		listing,listed:=folder_listing(project.path(lib.root,path,allocator=context.temp_allocator),now)
		key=base.hash_combine(key,listing)
		settled&&=listed
	}
	sources:=make([dynamic]string,context.temp_allocator)
	texts:=make(map[string][]byte,context.temp_allocator)
	names,loaded,known:=library_names_take(lib,key)
	if known {
		append(&sources,..engine_sources(lib.root,lib.packages,listed_only=true))
		for file in loaded {
			if !slice.contains(sources[:],file) {append(&sources,file)}
		}
	} else {
		names=make(map[string]bool,context.temp_allocator)
		for path in lib.packages {
			errors:=make([dynamic]string,context.temp_allocator)
			_,files,_:=sources_read(project.path(lib.root,path,allocator=context.temp_allocator),&errors,context.temp_allocator,parsed=parsed)
			declared_named(files,skip,&names)
		}
		append(&sources,..engine_sources(lib.root,lib.packages,texts=&texts))
		listed:=engine_sources(lib.root,lib.packages,listed_only=true)
		extra:=make([dynamic]string,context.temp_allocator)
		for file in sources {
			if !slice.contains(listed,file) {append(&extra,file)}
		}
		if settled {library_names_keep(lib,key,names,extra[:])}
	}
	// Without the hashes of what it names, every build of the engine builds it again.
	if !base.is_file(engine.declared) {append(&sources,engine.stamp)}
	hashed:=make([dynamic]string,context.temp_allocator)
	append(&hashed,..flags)
	append(&hashed,fmt.tprintf("<declare %d>",DECLARE_VERSION),fmt.tprintf("<declarations %v %x>",engine.mode,declared_key(declared,names)))
	compile,_=fingerprint(p.engine_root,compiler,hashed[:],sources[:],project_folder=p.root,texts=texts)
	when ODIN_OS==.Windows {compile=base.hash_combine(compile,CACHE_PDB_VERSION)}
	hash=compile
	// As the fingerprint reads them: the same in every checkout, so the cache gives each the same file.
	engine_root,project_root:=slashes(p.engine_root,context.temp_allocator),slashes(p.root,context.temp_allocator)
	for text in hashed {
		if strings.has_prefix(text,"-thread-count:") {continue}
		named=base.hash_combine(named,base.name_hash(root_relative(text,engine_root,project_root)))
	}
	// In the order of their names: a project lists its plugins in its own.
	linked:=make([dynamic]string,context.temp_allocator)
	for &other in libraries[:index] {
		needs:=lib.project_needs if other.project else lib.needs
		for path in other.packages {
			if !slice.contains(needs,path) {continue}
			append(&linked,other.file)
			break
		}
	}
	slice.sort(linked[:])
	for file in linked {
		hash=base.hash_combine(hash,base.name_hash(file))
		named=base.hash_combine(named,base.name_hash(file))
	}
	return
}

// Adds to the index the declarations of a library, as its declarations folder has them.
@(private)
plugin_library_declared :: proc(lib:^Plugin_Library,declared:^Declared) -> bool {
	_,decl:=plugin_folder_of(lib)
	return declared_add(declared,plugin_collection(lib),decl,lib.packages)
}

// Where a library keeps the record of its last compile (Link_Record).
@(private)
plugin_link_file :: proc(lib:^Plugin_Library) -> string {
	return strings.concatenate({lib.stamp[:len(lib.stamp)-len(".stamp")],".link"},context.temp_allocator)
}

// Writes the stage and the declarations of a library, with what each declares
// and names (DECLARED_NAMES), and its module definition on Windows, which
// names it by the file it is published as. The stage is compiled as
// STAGE_COLLECTION, through which its packages import each other, while the
// others are their declarations. Its exports call through tables
// (Declare_Desc.slots) and it says which build it is (project.LIBRARY_BUILD),
// so that a program that runs it takes one built again in place. The errors
// say what keeps a source from being declared; changed, what it declares.
@(private)
plugin_library_prepare :: proc(lib:^Plugin_Library,defines:[]string,parsed:^Parsed=nil) -> (errors:[]string,changed:Declare_Changed) {
	_,decl:=plugin_folder_of(lib)
	errors,changed=declare({root=lib.root,packages=lib.packages,binary=plugin_collection(lib),library=lib.linked,stage=lib.stage,decl=decl,staged=STAGE_COLLECTION,names=true,slots=true,definition=plugin_definition(lib),defines=defines,parsed=parsed})
	if len(errors)>0 {return}
	entry_write(lib.stage,PLUGIN_ENTRY,entry_imports(STAGE_COLLECTION,lib.packages)[:])
	build:=fmt.tprintf("package %s\n\n@(export,link_name=%q) __mirai_build :: proc \"contextless\" () -> u64 {{return 0x%x}}\n",PLUGIN_ENTRY,project.LIBRARY_BUILD,lib.build)
	if _,error:=write_changed(project.path(lib.stage,PLUGIN_ENTRY,"build.odin",allocator=context.temp_allocator),build);error!=nil {
		errors=make([]string,1)
		errors[0]=fmt.aprintf("%s: the build of the library could not be written",lib.stage)
	}
	return
}

// The module definition its stub is made from (plugin_stubs_make), one per
// family: what it names changes with every build.
@(private)
plugin_definition :: proc(lib:^Plugin_Library) -> string {
	return project.path(lib.stage,fmt.tprintf("%s.def",lib.family),allocator=context.temp_allocator)
}

// The compiler's command for a library, which writes it to staged.
@(private)
plugin_command :: proc(lib:^Plugin_Library,compiler,engine_root,engine_decl,staged:string,flags:[]string,allocator:=context.allocator) -> []string {
	command:=make([dynamic]string,allocator)
	append(&command,compiler,"build",project.path(lib.stage,PLUGIN_ENTRY,allocator=allocator))
	folder,_:=plugin_folder_of(lib)
	append(&command,fmt.aprintf("-collection:mirai=%s",engine_decl,allocator=allocator),fmt.aprintf("-collection:%s=%s",STAGE_COLLECTION,lib.stage,allocator=allocator))
	append(&command,fmt.aprintf("-collection:plugins=%s",project.path(folder,"decl",allocator=context.temp_allocator),allocator=allocator))
	// The code of the project sees its own plugins and game/ through their declarations.
	if lib.project {append(&command,fmt.aprintf("-collection:project=%s",project.path(folder,"decl-project",allocator=context.temp_allocator),allocator=allocator))}
	append(&command,fmt.aprintf("-out:%s",staged,allocator=allocator))
	append(&command,..flags)
	append(&command,"-json-errors")
	file:=project.library_file(lib.file,context.temp_allocator)
	// The library of the project finds them in their folder, and they find each other there.
	when ODIN_OS==.Linux {linker_flags_append(&command,fmt.tprintf("-Wl,-soname,%s -Wl,-rpath,$ORIGIN %s",file,LIBRARY_OWN_RUNTIME),allocator)}
	else when ODIN_OS==.Darwin {linker_flags_append(&command,fmt.tprintf("-Wl,-install_name,@rpath/%s -Wl,-rpath,@loader_path %s",file,LIBRARY_OWN_RUNTIME),allocator)}
	else when ODIN_OS==.Windows {
		linker_flags_append(&command,"/NOIMPLIB",allocator)
		append(&command,fmt.aprintf("-pdb-name:%s",plugin_staged_pdb(staged,lib.library),allocator=allocator))
	}
	return command[:]
}

@(private)
plugin_staged_pdb :: proc(staged,published:string) -> string {
	return project.path(os.dir(staged),os.base(binary_pdb(published)),allocator=context.temp_allocator)
}

// Whether every plugin library of the project stands as its stamp says,
// without writing anything: a library whose declarations would change after
// one it depends on is built again counts as standing until then.
plugins_current :: proc(p:^project.Project,compiler:string,dev:bool,engine:Engine_Mode,parsed:^Parsed=nil) -> bool {
	libraries,_:=plugin_libraries_built(p,dev,context.temp_allocator,parsed)
	if len(libraries)==0 {return true}
	if plugins_cut_read(p.root,plugins_mode(p,dev))!=plugins_cut(libraries) {return false}
	flags:=plugin_flags(p,dev,context.temp_allocator)
	paths:=project_engine(p,engine,context.temp_allocator)
	declared:=declared_read(paths.declared,context.temp_allocator)
	for &lib,i in libraries {
		saved,built,stamped:=stamp_read(lib.stamp)
		if !stamped || !plugin_library_named(p.root,&lib,built,context.temp_allocator) {return false}
		hash,_,_:=plugin_library_hashes(p,libraries,i,compiler,flags,paths,declared,parsed)
		if !base.is_file(lib.library) || !base.is_file(lib.linked) || saved!=hash {return false}
		plugin_library_declared(&lib,&declared)
	}
	return true
}

// How many plugin libraries the shared cache keeps, the last used first: those
// of a few builds of every part and optimization of the branches being worked on.
@(private)
PLUGIN_CACHE_ENTRIES :: 256

// A plugin library in the cache every checkout of the repository shares, by
// what it is built from (plugin_library_hashes): built once, by whichever
// checkout gets there first. Its stage, its declarations and the
// declarations it compiles against are written by every checkout, from the
// same sources.
@(private)
plugin_cache_entry :: proc(engine_root:string,lib:^Plugin_Library,hash:u64) -> string {
	return project.path(workspace.cache_folder(engine_root,"plugins",context.temp_allocator),fmt.tprintf("%x-%s",hash,lib.family),allocator=context.temp_allocator)
}

// Keeps a library just built in the cache; what links against it on Windows
// is made from its declarations (import_libraries_make).
@(private)
plugin_cache_store :: proc(engine_root:string,lib:^Plugin_Library,hash:u64) {
	entry:=plugin_cache_entry(engine_root,lib,hash)
	staging,fresh:=cache_entry_begin(entry)
	if !fresh {return}
	if !cache_binary_copy(project.path(staging,os.base(lib.library),allocator=context.temp_allocator),lib.library) {
		_=os.remove_all(staging)
		return
	}
	// The job trims the cache once it ends (plugin_cache_trim).
	cache_entry_commit(entry,staging)
}

// How many libraries of each group the shared cache keeps, the last used
// first: the one each of two projects or checkouts builds and the one before,
// to which going back from a switch of the hot plugins builds nothing. A
// group weighs as much as tens of plugin libraries.
@(private)
PLUGIN_GROUP_CACHE_ENTRIES :: 4

// Keeps the PLUGIN_CACHE_ENTRIES libraries of the shared cache used last, and
// of those of each group of libraries, PLUGIN_GROUP_CACHE_ENTRIES.
@(private)
plugin_cache_trim :: proc(engine_root:string,libraries:[]Plugin_Library) {
	folder:=workspace.cache_folder(engine_root,"plugins",context.temp_allocator)
	for &lib in libraries {
		if lib.name==PLUGIN_GROUP {cache_trim(folder,PLUGIN_GROUP_CACHE_ENTRIES,suffix=fmt.tprintf("-%s",lib.family))}
	}
	cache_trim(folder,PLUGIN_CACHE_ENTRIES)
}

// Publishes the library of an entry. False when the cache has none or
// it cannot be copied.
@(private)
plugin_cache_take :: proc(engine_root:string,lib:^Plugin_Library,hash:u64) -> bool {
	entry:=plugin_cache_entry(engine_root,lib,hash)
	if !cache_entry_complete(entry) {return false}
	name:=project.library_file(lib.file,context.temp_allocator)
	from:=project.path(entry,name,allocator=context.temp_allocator)
	if !cached_binary_publish(lib.library,from) {return false}
	cache_entry_used(entry)
	return true
}
