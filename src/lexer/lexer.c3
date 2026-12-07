module lexer;
import common;
import globals;
import std::collections;
import libc;
import log;
import debug;
import std::core::string::conv;

faultdef INVALID_TOKEN;

fn List{Token} run_lexer(CompilationContext* ctx, Allocator outputAllocator)
{
	Lexer lexer = { };
	lexer.init(ctx, outputAllocator);
	lexer.parse_tokens();
	debug::@print_tokens(&lexer);
	return lexer.output;
}

struct Lexer
{
	ProgramSource* source;
	InternedString* currentFile;
	List{Token} output;
	FileID currentFileId;
	int line;
	int charHead;
	int column;
	int start;
}


fn void Lexer.init(Lexer* this, CompilationContext* ctx, Allocator outputAllocator)
{
	this.source = &ctx.source;
	this.output.init(outputAllocator, 1024);
	this.currentFileId = 0;
	this.currentFile = &this.source.files[this.currentFileId].fileContents;
}

fn void Lexer.print_tokens(Lexer* this)
{
	foreach (t : this.output)
	{
		log::logn("[%s: \"%s\"]", t.tokenType, t.value());
	}
}

fn void Lexer.parse_tokens(Lexer* this)
{
	foreach (fileIdx, &file : this.source.files)
	{
		this.line = 1;
		this.charHead = 0;
		this.column = 0;
		this.start = 0;
		this.currentFileId = (int)fileIdx;
		this.currentFile = &file.fileContents;
		while (!this.is_at_end())
		{
			this.parse_token();
		}
		this.add_token(TokenType.EOF);
	}
	this.add_token(TokenType.EOP);
}

fn void Lexer.parse_token(Lexer* this)
{
	this.start = this.charHead;
	char character = this.advance();
	this.column += 1;

	switch (character)
	{
		case ' ':  discard_token();
		case '\r': discard_token();
		case '\t': discard_token();
		case '(':  this.add_token(TokenType.LEFT_PAREN);
		case ')':  this.add_token(TokenType.RIGHT_PAREN);
		case '*':  this.add_token(TokenType.STAR);
		case ';':  this.add_token(TokenType.SEMICOLON);
		case '{':  this.add_token(TokenType.LEFT_BRACE);
		case '}':  this.add_token(TokenType.RIGHT_BRACE);
		case ',':  this.add_token(TokenType.COMMA);
		case '.':  this.add_token(TokenType.DOT);
		case '&':  this.add_token(TokenType.AMPERSAND);
		case '[':  this.add_token(TokenType.OPEN_BRACKET);
		case ']':  this.add_token(TokenType.CLOSE_BRACKET);
		case '<':  this.add_token(this.match_c('=') ? TokenType.LESS_EQUAL : TokenType.LESS);
		case '>':  this.add_token(this.match_c('=') ? TokenType.GREATER_EQUAL : TokenType.GREATER);
		case '!':  this.add_token(this.match_c('=') ? TokenType.BANG_EQUAL : TokenType.BANG);
		case '=':  this.add_token(this.match_c('=') ? TokenType.EQUAL_EQUAL : TokenType.EQUAL);
		case '\'': this.rune();
		case '+':  this.plus();
		case '-':  this.minus();
		case '"':  this.string();
		case ':':
			if (this.match_c(':'))
			{
				this.add_token(TokenType.QUALIFIER);
				return;
			}
			this.error_lin(this.line, this.column, "qualifiers have this shape: module::functionName");
		case '/':
			if (this.match_c('/'))
			{
				while (this.peek() != '\n' && !this.is_at_end())
				{
					this.advance();
				}
			}
			else
			{
				this.add_token(TokenType.SLASH);
			}

		case '\n':
			this.line += 1;
			this.column = 0;
			discard_token();

		default:
			if (common::is_digit(character))
			{
				this.number();
			}
			else if (common::is_alpha_ascii(character) || common::is_ref_char(character))
			{
				this.keyword();
			}
			else
			{
				this.error_lin(this.line, this.column, "unsupported character '%c'", character);
			}
	}
}

fn char Lexer.advance(Lexer* this)
{
	return this.currentFile.text()[this.charHead++];
}

fn bool Lexer.is_at_end(Lexer* this)
{
	return this.charHead >= this.currentFile.text().len;
}

fn bool Lexer.match_c(Lexer* this, char c)
{
	if (this.is_at_end()) return false;
	if (this.peek() == c)
	{
		this.advance();
		return true;
	}
	return false;
}

fn bool Lexer.match_s(Lexer* this, String str)
{
	if (this.is_at_end()) return false;

	int indexBeforeMatch = this.charHead;
	this.charHead--;
	foreach (letter : str)
	{
		if (this.peek() != letter)
		{
			this.charHead = indexBeforeMatch;
			return false;
		}
		this.advance();
	}


	char nextChar = this.peek();
	if (nextChar != '\0' && common::is_alpha_ascii(nextChar))
	{
		this.charHead = indexBeforeMatch;
		return false;
	}

	return true;
}

fn char Lexer.peek(Lexer* this)
{
	if (this.is_at_end()) return '\0';
	return this.currentFile.text()[this.charHead];
}

fn char Lexer.previous(Lexer* this)
{
	return this.peek_at(-1);
}

fn char Lexer.peek_at(Lexer* this, int distance)
{
	if (this.is_at_end()) return '\0';
	return this.currentFile.text()[this.charHead + distance];
}


fn void Lexer.add_token(Lexer* this, TokenType tokenType)
{
	assert(this.start <= this.charHead);
	assert(this.charHead <= this.currentFile.text().len);
	InternedString fileName       = this.source.files[this.currentFileId].fileName;
	String lexeme                 = this.currentFile.text()[this.start..this.charHead - 1];
	InternedString internedLexeme = globals::internedSourceStrings.get_or_intern(lexeme);
	Token token                   = { .tokenType = tokenType, .fileName = fileName, .line = this.line, .string = internedLexeme };
	this.output.push(token);
}


fn void Lexer.plus(Lexer* this)
{
	if (this.match_c('+'))
	{
		this.add_token(TokenType.INCREMENT);
	}
	else
	{
		this.add_token(TokenType.PLUS);
	}
}

fn void Lexer.minus(Lexer* this)
{
	if (this.match_c('-'))
	{
		this.add_token(TokenType.DECREMENT);
	}
	else
	{
		this.add_token(TokenType.MINUS);
	}
}

fn void Lexer.rune(Lexer* this)
{
	this.start = this.charHead;

	if (this.is_at_end() || this.peek() == '\n' || this.peek() == '\r')
	{
		this.error_lin(this.line, this.column, "Unterminated rune.");
		return;
	}

	if (this.peek() == '\'')
	{
		this.error_lin(this.line, this.column, "Runes cannot be empty");
		this.advance();
		return;
	}

	// bytes contains the number of bytes to read. Initialize it
	// to the remaining bytes in the file, capped at 4 for one UTF-8 scalar.
	sz bytes = this.currentFile.text().len - this.charHead;
	if (bytes > 4) bytes = 4;
	// Read a rune, the size in bytes will be stored in "bytes".
	Char32? rune = conv::utf8_to_char32(&this.currentFile.text()[this.charHead], &bytes);
	if (catch err = rune)
	{
		this.error_lin(this.line, this.column, "invalid rune");
		while (!this.is_at_end() && this.peek() != '\'' && this.peek() != '\n' && this.peek() != '\r')
		{
			this.advance();
		}
		if (!this.is_at_end() && this.peek() == '\'') this.advance();
		return;
	}
	// Advance by how many bytes we read.
	this.charHead += (int)bytes;

	if (this.is_at_end() || this.peek() == '\n' || this.peek() == '\r')
	{
		this.error_lin(this.line, this.column, "Unterminated rune.");
		return;
	}

	if (this.peek() != '\'')
	{
		this.error_lin(this.line, this.column, "Rune must contain exactly one Unicode value");
		while (!this.is_at_end() && this.peek() != '\'' && this.peek() != '\n' && this.peek() != '\r')
		{
			this.advance();
		}
		if (!this.is_at_end() && this.peek() == '\'') this.advance();
		return;
	}

	this.add_token(TokenType.RUNE);

	if (!this.is_at_end() && this.peek() == '\'') this.advance();
}

fn void Lexer.string(Lexer* this)
{
	this.start = this.charHead;
	while (this.peek() != '"' && !this.is_at_end())
	{
		if (this.peek() == '\n')
		{
			this.line += 1;
		}
		this.advance();
	}

	if (this.is_at_end())
	{
		this.error_lin(this.line, this.column, "Unterminated string.");
		return;
	}

	this.add_token(TokenType.STRING_LITERAL);
	this.advance();
}

fn void Lexer.number(Lexer* this)
{
	bool isDecimal = false;
	bool isFloat   = false;

	while ((common::is_digit(this.peek()) || this.peek() == '.' || this.peek() == 'f') && !this.is_at_end())
	{
		if (this.peek() == '.' || this.peek() == 'f')
		{
			isDecimal = true;
			if (this.peek() == 'f')
			{
				isFloat = true;
			}
		}
		this.advance();
	}

	// If a letter immediately follows a number literal: 123abc → error
	if (common::is_alpha_ascii(this.peek()) && this.peek() != 'f')
	{
		this.error_lin(this.line, this.column, "Number literal cannot be immediately followed by letters");
		return;
	}

	if (this.is_at_end())
	{
		this.error_lin(this.line, this.column, "Unterminated number");
		return;
	}

	if (isDecimal)
	{
		if (isFloat)
		{
			this.add_token(TokenType.FLOAT);
		}
		else
		{
			this.add_token(TokenType.DOUBLE);
		}
	}
	else
	{
		this.add_token(TokenType.INTEGER);
	}
}

fn void Lexer.keyword(Lexer* this)
{
	foreach (k : common::keywords)
	{
		if (this.match_s(k.string))
		{
			this.add_token(k.tokenType);
			return;
		}
	}

	while (common::is_alpha_ascii(this.peek()) || common::is_digit(this.peek()) || common::is_ref_char(this.peek()))
	{
		this.advance();
	}
	this.add_token(TokenType.IDENTIFIER);
}

fn void discard_token()
{
}


fn void Lexer.error_lin(Lexer* this, int l, int c, String msg, args...)
{
	log::errlog("Error at %s, line: %s:%s ", this.source.files[this.currentFileId].fileName.text(), l, c);
	log::errlogn(msg, ...args);
}

fn void error_tok(Token token, String message)
{
	if (token.tokenType == TokenType.EOF)
	{
		log::errlogn("%d, at end, %s", token.line, message);
	}
	else
	{
		log::errlogn("%d, at '%s' %s", token.line, token.value(), message);
	}
}
