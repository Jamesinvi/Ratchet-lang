module common;
import globals;
import log;
import std::collections::list;

enum TokenType : char
{
	INVALID,

	// Single-character tokens.
	LEFT_PAREN,
	RIGHT_PAREN,
	LEFT_BRACE,
	RIGHT_BRACE,
	COMMA,
	DOT,
	MINUS,
	PLUS,
	SEMICOLON,
	SLASH,
	STAR,

	// One or two character tokens.
	BANG,
	BANG_EQUAL,
	EQUAL,
	EQUAL_EQUAL,
	GREATER,
	GREATER_EQUAL,
	LESS,
	LESS_EQUAL,
	QUALIFIER, // "::"
	INCREMENT, // "++"
	DECREMENT, // "--"

	// Literals.
	IDENTIFIER,
	STRING_LITERAL,
	INTEGER,
	FLOAT,
	DOUBLE,
	RUNE,

	// Keywords.
	USE,
	MODULE,
	AND,
	CLASS,
	ELSE,
	FALSE,
	FN,
	FOR,
	IF,
	NULL,
	OR,
	PRINT,
	RETURN,
	SUPER,
	THIS,
	TRUE,
	WHILE,
	ECHO,
	METHOD,
	AS,
	NEW,
	IN,
	INOUT,
	BREAK,
	CONTINUE,

	// Types.
	INTEGER_T,
	FLOAT_T,
	DOUBLE_T,
	STRUCT_T,
	BOOL_T,
	RUNE_T,
	INT_REF_GC,
	FLOAT_REF_GC,
	DOUBLE_REF_GC,
	BOOL_REF_GC,
	RUNE_REF_GC,
	INT_REF_NOGC,
	FLOAT_REF_NOGC,
	DOUBLE_REF_NOGC,
	BOOL_REF_NOGC,
	RUNE_REF_NOGC,

	// Arrays.
	OPEN_BRACKET,
	CLOSE_BRACKET,
	AMPERSAND,

	// Utility.
	EOF,
	EOP, // End of program
}

struct Keyword
{
	TokenType tokenType;
	String string;
}

struct Token
{
	InternedString string;
	InternedString fileName;
	int line;
	TokenType tokenType;
}

fn String Token.value(Token* this) @inline
{
	return this.string.text();
}

Keyword[*] keywords = {
	{ .tokenType = USE, .string = "use" },
	{ .tokenType = MODULE, .string = "module" },
	{ .tokenType = QUALIFIER, .string = "::" },
	{ .tokenType = AND, .string = "and" },
	{ .tokenType = ELSE, .string = "else" },
	{ .tokenType = FALSE, .string = "false" },
	{ .tokenType = FN, .string = "fn" },
	{ .tokenType = FOR, .string = "for" },
	{ .tokenType = IF, .string = "if" },
	{ .tokenType = NULL, .string = "null" },
	{ .tokenType = OR, .string = "or" },
	{ .tokenType = PRINT, .string = "print" },
	{ .tokenType = RETURN, .string = "return" },
	{ .tokenType = THIS, .string = "this" },
	{ .tokenType = TRUE, .string = "true" },
	{ .tokenType = WHILE, .string = "while" },
	{ .tokenType = RUNE_REF_GC, .string = "rune&" },
	{ .tokenType = INT_REF_GC, .string = "int&" },
	{ .tokenType = FLOAT_REF_GC, .string = "float&" },
	{ .tokenType = DOUBLE_REF_GC, .string = "double&" },
	{ .tokenType = BOOL_REF_GC, .string = "bool&" },
	{ .tokenType = INTEGER_T, .string = "int" },
	{ .tokenType = RUNE_T, .string = "rune" },
	{ .tokenType = FLOAT_T, .string = "float" },
	{ .tokenType = DOUBLE_T, .string = "double" },
	{ .tokenType = ECHO, .string = "echo" },
	{ .tokenType = STRUCT_T, .string = "struct" },
	{ .tokenType = BOOL_T, .string = "bool" },
	{ .tokenType = NEW, .string = "new" },
	{ .tokenType = ECHO, .string = "echo" },
	{ .tokenType = AS, .string = "as" },
	{ .tokenType = METHOD, .string = "method" },
	{ .tokenType = IN, .string = "in" },
	{ .tokenType = INOUT, .string = "inout" },
	{ .tokenType = BREAK, .string = "break" },
	{ .tokenType = CONTINUE, .string = "continue" },
};

// -------------Token based matches--------------

fn bool Token.matches_type(Token* t, TokenType toCheck) @inline
{
	return t.tokenType == toCheck;
}


// ------------TokenType based matches------------

fn bool TokenType.is_builtin_type(TokenType* t)
{
	// c3fmt off
	return *t == TokenType.NULL
	 	|| *t == TokenType.INTEGER_T
	 	|| *t == TokenType.FLOAT_T		
	 	|| *t == TokenType.DOUBLE_T
	 	|| *t == TokenType.BOOL_T
	 	|| *t == TokenType.RUNE_T;
	// c3fmt on
}

fn bool TokenType.is_builtin_ref_like(TokenType* t)
{
	// c3fmt off
	return *t == TokenType.INT_REF_GC
	 	|| *t == TokenType.FLOAT_REF_GC
	 	|| *t == TokenType.DOUBLE_REF_GC		
	 	|| *t == TokenType.BOOL_REF_GC
	 	|| *t == TokenType.RUNE_REF_GC;
	// c3fmt on
}

fn bool TokenType.is_builtin_ptr(TokenType* t)
{
	// c3fmt off
	return *t == TokenType.INT_REF_NOGC
	 	|| *t == TokenType.FLOAT_REF_NOGC
	 	|| *t == TokenType.DOUBLE_REF_NOGC		
	 	|| *t == TokenType.BOOL_REF_NOGC
	 	|| *t == TokenType.RUNE_REF_NOGC;
	// c3fmt on
}

fn bool Token.is_builtin_type(Token* t) @inline
{
	return t.tokenType.is_builtin_type();
}

fn bool Token.is_builtin_ref_like(Token* t) @inline
{
	return t.tokenType.is_builtin_ref_like();
}

fn bool Token.is_builtin_ptr(Token* t) @inline
{
	return t.tokenType.is_builtin_ptr();
}
