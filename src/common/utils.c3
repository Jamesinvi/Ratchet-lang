module common;
import libc;
import log;
import std::collections::list;
import std::core::ascii;

fn bool is_digit(char c) @inline
{
	return ascii::is_digit(c);
}

fn bool is_alpha_ascii(char c) @inline
{
	return ascii::is_alpha(c);
}

fn bool is_identifier_start(char c) @inline
{
	return is_alpha_ascii(c) || c == '_';
}

fn bool is_identifier_continue(char c) @inline
{
	return is_identifier_start(c) || is_digit(c);
}

fn bool is_ref_char(char c) @inline
{
	return (c == '&' || c == '*');
}

fn void list_append_fill(List{Type}* list, Type val, sz maxSize)<Type>
{
	list.reserve(maxSize);
	for (sz i = 0; i < maxSize; i++)
	{
		list.push(val);
	}
}

fn void list_set_values(List{Type}* list, Type val)<Type>
{
	for (sz i = 0; i < list.len(); i++)
	{
		(*list)[i] = val;
	}
}

<*
 Helper to align fields so that all fields respect their alignment, so if i have an int at the top of the stack
 and i need to store a double, i add 4 bytes of padding so alignment is correct, vm thanks us
*>
fn short align_offset(short offset, short alignment)
{
	short remainder = offset % alignment;
	if (remainder == 0)
	{
		return offset;
	}
	return offset + (alignment - remainder);
}
