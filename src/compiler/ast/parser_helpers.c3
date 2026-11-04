module compiler::parser;
import common;
import globals;
import std::collections::list;
import libc;
import debug;
import log;


// ---------- Basic token helpers ----------

fn void Parser.advance(Parser* this)
{
	this.previous = this.current;
	this.current++;
}

fn void Parser.consume(Parser* this, TokenType type, String msg)
{
	if (this.current.tokenType == type)
	{
		this.advance();
		return;
	}
	this.error(msg);
}

fn bool Parser.match(Parser* this, TokenType ...tokenTypes)
{
	foreach (type : tokenTypes)
	{
		if (this.current.tokenType == type)
		{
			this.advance();
			return true;
		}
	}
	return false;
}

fn bool Parser.check(Parser* this, TokenType tokenType)
{
	return this.current.matches_type(tokenType);
}

fn bool Parser.check_var_declaration(Parser* this)
{
	// Recognize a type followed by a variable name without resolving the type.
	Token* token = this.current;
	if (token.is_builtin_type() || token.is_builtin_ref_like() || token.is_builtin_ptr()) return true;
	if (token.tokenType != TokenType.IDENTIFIER) return false;
	token++;
	if (token.tokenType == TokenType.QUALIFIER)
	{
		token++;
		if (token.tokenType != TokenType.IDENTIFIER) return false;
		token++;
	}
	if (token.tokenType == TokenType.OPEN_BRACKET)
	{
		token++;
		bool heapArray = token.tokenType == TokenType.CLOSE_BRACKET;
		if (!heapArray && token.tokenType == TokenType.INTEGER) token++;
		if (token.tokenType != TokenType.CLOSE_BRACKET) return false;
		token++;
		if (heapArray)
		{
			if (token.tokenType != TokenType.AMPERSAND && token.tokenType != TokenType.STAR) return false;
			token++;
		}
	}
	return token.tokenType == TokenType.IDENTIFIER;
}

// ---------- Errors / Debug ----------

fn void Parser.warning(Parser* this, String msg)
{
	this.warning_at(this.previous, msg);
}

fn void Parser.warning_at(Parser* this, Token* token, String msg)
{
	if (this.panicMode) return;

	log::errlog("[line %d] Warning", token.line);
	log::errlog(" at '%s'", token.value());
	log::errlog(", %s \n", msg);
}

fn void Parser.error(Parser* this, String msg, args...)
{
	this.error_at(this.previous, msg, ...args);
}

fn void Parser.error_at(Parser* this, Token* token, String msg, args...)
{
	if (this.panicMode) return;

	@pool()
	{
		String fileName;
		String? fileNameExtracted = token.fileName.text().file_tbasename();
		if (catch err = fileNameExtracted)
		{
			fileName = token.fileName.text();
		}
		else
		{
			fileName = fileNameExtracted;
		}
		log::errlog("['%s', line %d] Error", fileName, token.line);
	};
	this.hadError = true;
	this.panicMode = true;

	if (token.tokenType == TokenType.EOF)
	{
		log::errlog(" at end, ");
	}
	else
	{
		log::errlog(" at '%s', ", token.value());
	}

	log::errlogn(msg, ...args);
}

// ---------- Identifier helpers ----------

fn bool identifiers_equal(Token* a, Token* b) @inline
{
	return strings_equal(a.value(), b.value());
}

fn bool strings_equal(String a, String b)
{
	if (a.len != b.len) return false;
	return libc::memcmp(a, b, a.len) == 0;
}


// ---------- Program entry ----------

fn void Parser.emit_program_call(Parser* this)
{
}

// ---------- Bytecode helpers ----------

fn ushort Parser.ensure_constant(Parser* this, int constantIndex)
{
	if (constantIndex > ushort::max)
	{
		this.error("Too many constants in one chunk");
		return 0;
	}
	return (ushort)constantIndex;
}

fn ExprIdx Parser.push_expr_get_idx(Parser* this, Expr* expr)
{
	ExprIdx index = (ExprIdx)this.outputAst.expressions.len();
	this.outputAst.expressions.push(*expr);
	return index;
}

fn DeclIdx Parser.push_decl_get_idx(Parser* this, Decl* decl)
{
	DeclIdx index = (DeclIdx)this.outputAst.declarations.len();
	this.outputAst.declarations.push(*decl);
	return index;
}

fn NameIdx Parser.push_name_get_idx(Parser* this, String toCopy)
{
	NameIdx index           = (NameIdx)this.outputAst.names.len();
	InternedString stringId = globals::internedSourceStrings.get_or_intern(toCopy);
	this.outputAst.names.push(stringId);
	assert(this.outputAst.names.len() == (sz)index + 1);
	return index;
}

fn StmtIdx Parser.push_stmt_get_idx(Parser* this, Stmt* stmt)
{
	StmtIdx idx = (StmtIdx)this.outputAst.statements.len();
	this.outputAst.statements.push(*stmt);
	return idx;
}

fn Span Parser.span_from_token(Parser* this, Token* token)
{
	return { .moduleId = this.currentModuleId, .fileName = token.fileName, .line = token.line };
}

fn ModuleID Parser.get_module_id_from_name(Parser* this, Token* nameToken)
{
	ModuleID? moduleId = this.ctx.moduleNamesToIds.get(nameToken.value());
	if (catch notFound = moduleId)
	{
		this.error_at(nameToken, "Unknown module '%s'", nameToken.value());
		return 0;
	}
	return moduleId;
}

