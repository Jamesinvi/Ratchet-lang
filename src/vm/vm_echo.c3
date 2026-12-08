module vm;
import runtime;
import common;
import std::io;

macro Vm.echo(Vm* vm, BCInstruction* inst, $Type)
{
	// use the vm output stream. stdout by default
	$if $Type == uptr:
		TypeInfo pointeeType = (&vm.program.typeInfoTable[inst.typeInfoIdx]).pointee_type();
		switch (pointeeType.type)
		{
			case ValueType.INT:    vm.print_value_from_heap(inst.leftOffset, int);
			case ValueType.FLOAT:  vm.print_value_from_heap(inst.leftOffset, float);
			case ValueType.DOUBLE: vm.print_value_from_heap(inst.leftOffset, double);
			case ValueType.BOOL:   vm.print_value_from_heap(inst.leftOffset, bool);
			default:               unreachable();
		}
	$else
		$Type* val = ($Type*)&vm.stack[vm.frame.base + inst.leftOffset];
		io::fprintfn(vm.output, "%s", *val);
	$endif
}

fn void Vm.echo_string(Vm* vm, BCInstruction* inst) @inline
{
	StringIdx* stringIdx = (StringIdx*)&vm.stack[vm.frame.base + inst.leftOffset];
	// use the vm output stream. stdout by default
	io::fprintfn(vm.output, "%s", vm.program.strings[*stringIdx]);
}

fn void Vm.echo_array(Vm* vm, BCInstruction* inst) @inline
{
	TypeInfo* typeInfo = &vm.program.typeInfoTable[inst.typeInfoIdx];
	void* buffer;
	int length;
	// inline arrays have their info directly in the table. The buffer is the stack itself
	if (typeInfo.type == ValueType.ARR_INLINE)
	{
		buffer = &vm.stack[vm.frame.base + inst.leftOffset];
		length = typeInfo.arraySize;
	}
	else
	{
		// heap arrays use the handle, which contains the info. The buffer is accessed through the handle
		ArrayHandle* handle = *(ArrayHandle**)&vm.stack[vm.frame.base + inst.leftOffset];
		if (handle == null)
		{
			io::fprint(vm.output, "null\n")!!;
			return;
		}

		buffer = handle.buffer;
		length = handle.length;
	}

	TypeInfo elementType = typeInfo.element_type();
	switch (elementType.type)
	{
		case ValueType.INT:    print_arr_values(vm, buffer, length, int);
		case ValueType.FLOAT:  print_arr_values(vm, buffer, length, float);
		case ValueType.DOUBLE: print_arr_values(vm, buffer, length, double);
		case ValueType.RUNE:   print_arr_values(vm, buffer, length, Char32);
		case ValueType.BOOL:   print_arr_values(vm, buffer, length, bool);
		case ValueType.PTR:
		case ValueType.REF:
			TypeInfo pointeeType = elementType.pointee_type();
			switch (pointeeType.type)
			{
				case ValueType.INT:    print_arr_refs(vm, buffer, length, int);
				case ValueType.FLOAT:  print_arr_refs(vm, buffer, length, float);
				case ValueType.DOUBLE: print_arr_refs(vm, buffer, length, double);
				case ValueType.RUNE:   print_arr_refs(vm, buffer, length, Char32);
				case ValueType.BOOL:   print_arr_refs(vm, buffer, length, bool);
				default:               unreachable();
			}
		default: unreachable();
	}
}

macro void print_arr_values(Vm* vm, void* buffer, int len, $Type)
{
	$Type* typedBuf = ($Type*)buffer;

	$if $Type == Char32:
		for (int i = 0; i < len; i++)
		{
			$Type element = typedBuf[i];
			io::fprintf(vm.output, "%c", element)!!;
		}
	$else
		// C3 magically returns "[elt1, elt2, elt3]" formatting <3
		io::fprint(vm.output, typedBuf[:len])!!;
	$endif
}

macro void print_arr_refs(Vm* vm, void* buffer, int len, $Type)
{
	// each element is a pointer, so it's basically a pointer to pointers.
	$Type** typedBuf = ($Type**)buffer;

	$if $Type != Char32:
		io::fprint(vm.output, "[")!!;
	$endif

	for (int i = 0; i < len; i++)
	{
		$if $Type != Char32:
			if (i > 0) io::fprint(vm.output, ", ")!!;
		$endif

		if (typedBuf[i] == null)
		{
			io::fprint(vm.output, "null")!!;
			continue;
		}

		// Every element is a pointer, so dereference here
		$Type element = *(typedBuf[i]);

		$if $Type == Char32:
			io::fprintf(vm.output, "%c", element)!!;
		$else
			io::fprintf(vm.output, "%s", element)!!;
		$endif
	}

	$if $Type != Char32:
		io::fprint(vm.output, "]")!!;
	$endif
}
