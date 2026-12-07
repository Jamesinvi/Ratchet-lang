module compiler::parser;
import common;
import log;
import debug;
import std::collections::list;
import std::collections::map;
import globals;
alias Byte = char;

faultdef PARSE_ERROR;

fn ProgramAst? run_parser(List{Token} tokens, CompilationContext* ctx, Allocator outputAllocator)
{
	Parser parser = { };
	parser.init(tokens, ctx, outputAllocator);
	return parser.run();
}

struct Parser
{
	List{Token} input;
	ProgramSource* source;
	CompilationContext* ctx;
	Token* current;
	Token* previous;
	ModuleID currentModuleId;
	ProgramAst outputAst;
	bool hadError;
	bool panicMode;
	Allocator outputAllocator;
}

// ---------- Lifecycle ----------

fn void Parser.init(Parser* this, List{Token} tokens, CompilationContext* ctx, Allocator outputAllocator)
{
	this.ctx = ctx;
	this.outputAllocator = outputAllocator;
	this.input = tokens;
	this.hadError = false;
	this.panicMode = false;
	this.currentModuleId = 0;
	this.source = &ctx.source;

	this.current = &(this.input[0]);
	this.previous = this.current;

	this.outputAst = { };
	this.outputAst.init(this.source.modules.len, outputAllocator);
	this.outputAst.source = this.source;
	this.outputAst.moduleAsts = alloc::new_array(this.outputAllocator, ModuleAst, this.source.modules.len);
}

// ---------- Top-level compile pipeline ----------

fn ProgramAst? Parser.run(Parser* parser)
{
	while (!parser.hadError && !parser.match(TokenType.EOP))
	{
		if (parser.match(TokenType.MODULE))
		{
			parser.consume(TokenType.IDENTIFIER, "Modules must be followed by a name");
			parser.currentModuleId = parser.get_module_id_from_name(parser.previous);
			parser.consume(TokenType.SEMICOLON, "Module name must be followed by ';'");
		}
		else if (parser.match(TokenType.USE))
		{
			StmtIdx useStmtIdx = parser.use_statement();
			parser.outputAst.moduleAsts[parser.currentModuleId].moduleImports.push(useStmtIdx);
		}
		else
		{
			parser.declaration();
		}
	}
	if (parser.hadError)
	{
		return PARSE_ERROR~;
	}
	return parser.outputAst;
}

// ---------- Declarations & statements ----------

fn void Parser.declaration(Parser* this)
{
	if (this.match(TokenType.FN))
	{
		this.outputAst.moduleAsts[this.currentModuleId].moduleDeclarations.push(this.fun_declaration());
	}
	else if (this.match(TokenType.STRUCT_T))
	{
		this.outputAst.moduleAsts[this.currentModuleId].moduleDeclarations.push(this.struct_declaration());
	}
	else if (this.check_var_declaration())
	{
		this.outputAst.moduleAsts[this.currentModuleId].moduleVarDecls.push(this.var_declaration());
	}
	else if (this.match(TokenType.EOF))
	{
		// noop
	}
	else
	{
		this.error("Only declarations are allowed at top level.");
		this.advance();
	}
}

fn StmtIdx Parser.statement(Parser* this)
{
	if (this.match(TokenType.ECHO))
	{
		return this.echo_statement();
	}
	else if (this.match(TokenType.LEFT_BRACE))
	{
		return this.block();
	}
	else if (this.match(TokenType.IF))
	{
		return this.if_statement();
	}
	else if (this.match(TokenType.WHILE))
	{
		return this.while_statement();
	}
	else if (this.match(TokenType.FOR))
	{
		return this.for_statement();
	}
	else if (this.match(TokenType.RETURN))
	{
		return this.return_statement();
	}
	else if (this.match(TokenType.BREAK))
	{
		return this.break_statement();
	}
	else if (this.match(TokenType.CONTINUE))
	{
		return this.continue_statement();
	}
	else
	{
		return this.expression_statement();
	}
}

fn StmtIdx Parser.break_statement(Parser* this)
{
	debug::@log_parse("break statement at %s", (this.previous - 1).value());
	Span span = this.span_from_token(this.previous);
	this.consume(TokenType.SEMICOLON, "Expected ';' after break");

	Stmt stmt = { .kind = StmtKind.BREAK };
	stmt.span = span;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.continue_statement(Parser* this)
{
	debug::@log_parse("continue statement at %s", (this.previous - 1).value());
	Span span = this.span_from_token(this.previous);
	this.consume(TokenType.SEMICOLON, "Expected ';' after continue");

	Stmt stmt = { .kind = StmtKind.CONTINUE };
	stmt.span = span;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.expression_statement(Parser* this)
{
	debug::@log_parse("expression_statement at %s", (this.previous - 1).value());
	Span span       = this.span_from_token(this.current);
	ExprIdx exprIdx = this.expression();
	this.consume(TokenType.SEMICOLON, "Expected ';' after statement.");

	Stmt stmt = { .kind = StmtKind.EXPR };
	stmt.span = span;
	stmt.exprStmt = exprIdx;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.echo_statement(Parser* this)
{
	debug::@log_parse("echo_statement at %s", (this.previous - 1).value());
	Span span       = this.span_from_token(this.previous);
	ExprIdx exprIdx = this.expression();
	this.consume(TokenType.SEMICOLON, "Expected ';' after statement.");

	Stmt stmt = { .kind = StmtKind.ECHO };
	stmt.span = span;
	stmt.echoStmt = exprIdx;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.use_statement(Parser* this)
{
	debug::@log_parse("use_statement at %s", this.previous.value());
	Span span = this.span_from_token(this.previous);
	this.consume(TokenType.IDENTIFIER, "Expected module name after 'use'");
	ModuleID moduleId = this.get_module_id_from_name(this.previous);
	this.consume(TokenType.SEMICOLON, "Expected ';' after statement.");

	UseStmt useStmt = { .moduleId = moduleId };
	Stmt stmt       = { .kind = StmtKind.USE, .useStmt = useStmt };
	stmt.span = span;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.return_statement(Parser* this)
{
	debug::@log_parse("return_statement at %s at %s", this.previous.value(), this.current.value());
	Span span = this.span_from_token(this.previous);

	Stmt stmt = { .kind = StmtKind.RETURN };
	stmt.span = span;

	if (this.check(TokenType.SEMICOLON))
	{
		this.consume(TokenType.SEMICOLON, "Expect ';' after return.");
		stmt.retStmt = { .value = NO_IDX };
		return this.push_stmt_get_idx(&stmt);
	}

	ExprIdx value = this.expression();
	this.consume(TokenType.SEMICOLON, "Expect ';' after return.");
	stmt.retStmt = { .value = value };
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.if_statement(Parser* this)
{
	debug::@log_parse("if_statement at %s", this.current.value());
	Span span = this.span_from_token(this.previous);

	this.consume(TokenType.LEFT_PAREN, "Expect '(' after 'if'.");
	ExprIdx condIdx = this.expression();
	this.consume(TokenType.RIGHT_PAREN, "Expect ')' after condition.");

	this.consume(TokenType.LEFT_BRACE, "Expect '{' after 'if' condition.");
	StmtIdx thenIdx = this.block();

	StmtIdx elseIdx = NO_IDX;
	if (this.match(TokenType.ELSE))
	{
		this.consume(TokenType.LEFT_BRACE, "Expect '{' after 'else'.");
		elseIdx = this.block();
	}

	Stmt stmt = { .kind = StmtKind.IF };
	stmt.span = span;
	stmt.ifStmt = { .cond = condIdx, .thenBlock = thenIdx, .elseBlock = elseIdx };
	return this.push_stmt_get_idx(&stmt);
}


fn StmtIdx Parser.while_statement(Parser* this)
{
	debug::@log_parse("while_statement at %s", this.current.value());
	Span span = this.span_from_token(this.previous);

	this.consume(TokenType.LEFT_PAREN, "Expect '(' after 'while'.");
	ExprIdx condIdx = this.expression();
	this.consume(TokenType.RIGHT_PAREN, "Expect ')' after condition.");

	this.consume(TokenType.LEFT_BRACE, "Expect '{' after 'while'");
	StmtIdx bodyIdx = this.block();

	Stmt stmt = { .kind = StmtKind.WHILE };
	stmt.span = span;
	stmt.whileStmt = { .cond = condIdx, .body = bodyIdx };
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.for_statement(Parser* this)
{
	debug::@log_parse("for_statement at %s", this.current.value());
	Span span = this.span_from_token(this.previous);

	this.consume(TokenType.LEFT_PAREN, "Expect '(' after 'for'.");
	StmtIdx initIdx   = NO_IDX;
	ExprIdx condIdx   = NO_IDX;
	ExprIdx updateIdx = NO_IDX;
	// All three are OPTIONAL, for(;;) is an accepted infinite loop
	if (!this.match(TokenType.SEMICOLON))
	{
		initIdx = this.var_declaration();
	}
	if (!this.match(TokenType.SEMICOLON))
	{
		condIdx = this.expression();
		this.consume(TokenType.SEMICOLON, "Expected ';' after condition");
	}
	if (!this.check(TokenType.RIGHT_PAREN))
	{
		updateIdx = this.expression();
	}
	this.consume(TokenType.RIGHT_PAREN, "Expect ')' after for.");
	this.consume(TokenType.LEFT_BRACE, "Expect '{' after 'for'");
	StmtIdx bodyIdx = this.block();

	Stmt stmt = { .kind = StmtKind.FOR };
	stmt.span = span;
	stmt.forStmt = { .init = initIdx, .cond = condIdx, .update = updateIdx, .body = bodyIdx };
	return this.push_stmt_get_idx(&stmt);
}


fn StmtIdx Parser.block(Parser* this)
{
	// assumes '{' was already consumed by the caller
	Stmt stmt = { .kind = StmtKind.BLOCK };
	stmt.span = this.span_from_token(this.previous);

	BlockStmt blockStmt = { };
	blockStmt.stmts.init(this.outputAllocator, 64);

	while (!this.check(TokenType.RIGHT_BRACE) && !this.check(TokenType.EOF))
	{
		StmtIdx child = this.statement_or_vardecl_in_block();
		if (child != NO_IDX)
		{
			blockStmt.stmts.push(child);
		}
	}

	this.consume(TokenType.RIGHT_BRACE, "Expected '}' after block");
	stmt.blockStmt = blockStmt;
	return this.push_stmt_get_idx(&stmt);
}

fn StmtIdx Parser.statement_or_vardecl_in_block(Parser* this)
{
	if (this.check_var_declaration())
	{
		return this.var_declaration();
	}
	if (this.match(TokenType.FN) || this.match(TokenType.STRUCT_T))
	{
		this.error("Functions/structs are not allowed inside blocks (top-level only).");
		return NO_IDX;
	}
	return this.statement();
}


// ---------- Struct declarations ----------

fn DeclIdx Parser.struct_declaration(Parser* this)
{
	debug::@log_parse("struct_declaration at %s", this.current.value());
	Span span = this.span_from_token(this.previous);

	// struct <name> { <fields> }
	this.consume(TokenType.IDENTIFIER, "Expected struct name after 'struct'");
	String name = this.previous.value();

	// Create the declaration now; the analyzer registers all names before resolving types.
	Decl structDecl = { .kind = DeclKind.STRUCT, .span = span };
	DeclIdx declIdx = this.push_decl_get_idx(&structDecl);
	Decl* decl      = &this.outputAst.declarations[declIdx];
	// Ensure fields list is initialized
	decl.span = span;
	decl.nameIdx = this.push_name_get_idx(name);
	decl.structDecl.fields.init(this.outputAllocator);
	decl.structDecl.methods.init(this.outputAllocator);

	this.consume(TokenType.LEFT_BRACE, "Expected '{' after struct name");
	int rightBraceExpected = 1;
	while (rightBraceExpected != 0 && !this.check(TokenType.EOF))
	{
		if (this.check_var_declaration())
		{
			// Parse field: <type> <name> ;
			TypeAst fieldType = this.parse_type_ast();
			this.consume(TokenType.IDENTIFIER, "Expected field name.");
			NameIdx fieldNameIdx = this.push_name_get_idx(this.previous.value());
			FieldAst field       = { .type = fieldType, .nameIdx = fieldNameIdx };
			int fieldsCount      = (int)decl.structDecl.fields.len();
			field.idxInFields = fieldsCount;
			decl.structDecl.fields.push(field);
			this.consume(TokenType.SEMICOLON, "Expected ';' after field");
		}
		else if (this.match(TokenType.METHOD))
		{
			TypeAst retType = this.parse_type_ast();
			this.consume(TokenType.IDENTIFIER, "Expected method name.");
			NameIdx methodNameIdx = this.push_name_get_idx(this.previous.value());
			MethodDeclAst method  = { };
			method.returnType = retType;
			method.nameIdx = methodNameIdx;
			method.structIdx = declIdx;
			// parse params + body
			this.consume(TokenType.LEFT_PAREN, "Expected '(' after method name");
			this.fill_fun_params(&method.params);
			this.consume(TokenType.LEFT_BRACE, "Expected '{' before function body");
			StmtIdx bodyIdx = this.block(); // block consumes the closing '}'
			method.body = bodyIdx;
			decl.structDecl.methods.push(method);
		}
		else if (this.match(TokenType.RIGHT_BRACE))
		{
			rightBraceExpected--;
		}
		else
		{
			this.error("Unexpected token in struct body.");
			this.advance();
		}
	}
	if (rightBraceExpected != 0)
	{
		this.error("Expected '}' after struct fields");
	}
	return declIdx;
}

fn ExprIdx Parser.dot(Parser* this, ExprIdx lhs)
{
	debug::@log_parse("dot at %s at %s", this.previous.value(), this.current.value());
	Span span = this.span_from_token(this.previous);

	String memberName = this.current.value();
	this.consume(TokenType.IDENTIFIER, "Expect property name after '.'.");

	NameIdx nameIdx = this.push_name_get_idx(memberName);

	Expr expr = { .kind = ExprKind.MEMBER };
	expr.span = span;
	expr.member = { .base = lhs, .memberIdx = nameIdx };
	ExprIdx index = this.push_expr_get_idx(&expr);
	// Method call?


	if (this.match(TokenType.LEFT_PAREN))
	{
		return this.call(index);
	}
	return index;
}

fn ExprIdx Parser.this_kwrd(Parser* this)
{
	debug::@log_parse("this_kwrd at %s", this.previous.value(), this.current.value());

	String memberName = this.current.value();
	Expr expr         = { .kind = ExprKind.THIS };
	expr.span = this.span_from_token(this.previous);
	ExprIdx index = this.push_expr_get_idx(&expr);
	return index;
}


// ---------- Variable declarations & access ----------

fn StmtIdx Parser.var_declaration(Parser* this)
{
	debug::@log_parse("var_declaration at %s", this.current.value());
	Span span = this.span_from_token(this.current);

	TypeAst type = this.parse_type_ast();
	this.consume(TokenType.IDENTIFIER, "Expected variable name");
	NameIdx nameIdx = this.push_name_get_idx(this.previous.value());

	ExprIdx initIdx = NO_IDX;
	if (this.match(TokenType.EQUAL))
	{
		initIdx = this.expression();
	}

	this.consume(TokenType.SEMICOLON, "Expected ';' after declaration");

	Stmt stmt = { .kind = StmtKind.DECL };
	stmt.span = span;
	stmt.varDecl = { .type = type, .nameIdx = nameIdx, .init = initIdx };
	return this.push_stmt_get_idx(&stmt);
}

fn ExprIdx Parser.variable(Parser* this)
{
	debug::@log_parse("variable at %s", this.previous.value());
	NameIdx qualifierIdx = NO_IDX;
	// Check for '::' in case this name refers to a module function or global
	if (this.check(TokenType.QUALIFIER))
	{
		// Get the module name
		qualifierIdx = this.push_name_get_idx(this.previous.value());
		// Consume :: and make sure there's some kind of identifier after
		this.advance();
		this.consume(TokenType.IDENTIFIER, "Expected a function or global name after '::'");
	}
	NameIdx nameIdx = this.push_name_get_idx(this.previous.value());
	ExprVar varExpr = { .name = nameIdx, .qualifier = qualifierIdx };
	Expr expr       = { .kind = ExprKind.VAR, .varExpr = varExpr };
	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

// ---------- Functions & calls ----------

fn DeclIdx Parser.fun_declaration(Parser* this)
{
	debug::@log_parse("fun_declaration at %s", this.current.value());
	Span span = this.span_from_token(this.previous);

	// return type
	TypeAst ret = this.parse_type_ast(); // consumes it

	// function name
	this.consume(TokenType.IDENTIFIER, "Expected function name after return type");

	// Record the signature and body; forward names are resolved during analysis.
	Decl functionDecl = { .kind = DeclKind.FUNCTION, .span = span };
	functionDecl.nameIdx = this.push_name_get_idx(this.previous.value());
	functionDecl.fnDecl.returnType = ret;
	DeclIdx declIdx = this.push_decl_get_idx(&functionDecl);
	Decl* decl      = &this.outputAst.declarations[declIdx];

	// parse params + body
	this.consume(TokenType.LEFT_PAREN, "Expected '(' after function name");
	this.fill_fun_params(&decl.fnDecl.params);

	this.consume(TokenType.LEFT_BRACE, "Expected '{' before function body");
	StmtIdx bodyIdx = this.block(); // block consumes the closing '}'
	decl.fnDecl.body = bodyIdx;

	return declIdx;
}


fn void Parser.fill_fun_params(Parser* this, List{ParamAst}* params)
{
	// assumes '(' has already been consumed
	// ensure list is initialized
	params.init(this.outputAllocator);

	if (!this.check(TokenType.RIGHT_PAREN))
	{
		do
		{
			ParamAst p = this.fun_param();
			if (params.len() >= Byte::max)
			{
				this.error("Can't have more than 255 parameters");
				break;
			}
			params.push(p);
		} while (this.match(TokenType.COMMA));
	}

	this.consume(TokenType.RIGHT_PAREN, "Expect ')' after parameters");
}


fn ParamAst Parser.fun_param(Parser* this)
{
	ParamAst param = { };
	param.span = this.span_from_token(this.current);
	param.passMode = ParamPassMode.VALUE;
	if (this.match(TokenType.IN))
	{
		param.passMode = ParamPassMode.IN;
	}
	else if (this.match(TokenType.INOUT))
	{
		param.passMode = ParamPassMode.INOUT;
	}
	TypeAst type = this.parse_type_ast();

	this.consume(TokenType.IDENTIFIER, "Expected parameter name");

	NameIdx nameIdx = this.push_name_get_idx(this.previous.value());
	param.type = type;
	param.nameIdx = nameIdx;

	return param;
}


fn TypeAst Parser.parse_type_ast(Parser* this)
{
	TypeAst type = this.parse_base_type_ast();
	if (this.hadError) return type;

	// All of the following block handles arrays
	// array types have a secondary suffix ("[]")
	StorageKind arrayStorage = StorageKind.NONE;
	short arraySize          = common::NO_LENGTH;
	if (this.match(TokenType.OPEN_BRACKET))
	{
		// T[]& or. T[]*
		if (!this.match(TokenType.INTEGER))
		{
			this.consume(TokenType.CLOSE_BRACKET, "Expected closing bracket");
			if (this.match(TokenType.AMPERSAND))
			{
				arrayStorage = StorageKind.REF_GC;
			}
			else if (this.match(TokenType.STAR))
			{
				arrayStorage = StorageKind.REF_NOGC;
			}
			else
			{
				this.error("Must either be an []& or []*");
				return { .tokenType = TokenType.NULL, .nameIdx = 0, .arraySize = common::NO_LENGTH };
			}
		}
		else
		{
			// Inline arrays have their size in the declaration T[25]
			int? parsedInt = this.previous.value().to_int();
			if (catch err = parsedInt)
			{
				this.error("Expected an integer size");
				return { .tokenType = TokenType.NULL, .nameIdx = 0, .arraySize = common::NO_LENGTH };
			}
			// Too big?
			if (parsedInt > short::max)
			{
				this.error("Max size is 32767");
				return { .tokenType = TokenType.NULL, .nameIdx = 0, .arraySize = common::NO_LENGTH };
			}
			arrayStorage = StorageKind.INLINE;
			arraySize = (short)parsedInt;
			this.consume(TokenType.CLOSE_BRACKET, "']' is required after size");
		}
	}
	type.arrayStorage = arrayStorage;
	type.arraySize = arraySize;
	return type;
}


fn TypeAst Parser.parse_base_type_ast(Parser* this)
{
	// Built-ins and named types share the same suffix handling; names resolve during analysis.
	TypeAst type = { .qualifier = NO_IDX, .span = this.span_from_token(this.current), .arraySize = common::NO_LENGTH };
	if (this.match(TokenType.IDENTIFIER))
	{
		String name = this.previous.value();
		if (this.match(TokenType.QUALIFIER))
		{
			type.qualifier = this.push_name_get_idx(name);
			this.consume(TokenType.IDENTIFIER, "Expected type name after '::'");
			name = this.previous.value();
		}
		type.tokenType = TokenType.IDENTIFIER;
		// The lexer accepts attached struct reference/pointer suffixes as part of the identifier.
		if (name.ends_with("&") || name.ends_with("*"))
		{
			type.referenceStorage = name.ends_with("&") ? StorageKind.REF_GC : StorageKind.REF_NOGC;
			name = name[..name.len - 2];
		}
		type.nameIdx = this.push_name_get_idx(name);
	}
	else if (this.current.is_builtin_type() || this.current.is_builtin_ref_like() || this.current.is_builtin_ptr())
	{
		this.advance();
		type.tokenType = this.previous.tokenType;
		type.nameIdx = this.push_name_get_idx(this.previous.value());
	}
	else
	{
		this.error_at(this.current, "Expected type");
	}
	return type;
}


fn ExprIdx Parser.call(Parser* this, ExprIdx lhs)
{
	Expr expr = { .kind = ExprKind.CALL };
	expr.span = this.span_from_token(this.previous);
	expr.call = { .callee = lhs, .memberCaller = NO_IDX };
	if (lhs < this.outputAst.expressions.len())
	{
		Expr* calleeExpr = &this.outputAst.expressions[lhs];
		if (calleeExpr.kind == ExprKind.MEMBER)
		{
			expr.call.memberCaller = calleeExpr.member.base;
		}
	}
	this.fill_call_args(&expr.call);
	ExprIdx exprIdx = this.push_expr_get_idx(&expr);
	return exprIdx;
}

fn void Parser.fill_call_args(Parser* this, ExprCall* exprCall)
{
	// We're CALLING a function, so we allow expressions as arguments
	// Consume as many as we can find.
	exprCall.argsStart = (ExprIdx)this.outputAst.args.len();

	List{ExprArg} tempList = { };
	tempList.init(tmem, 8);
	defer tempList.free();

	if (!this.check(TokenType.RIGHT_PAREN))
	{
		do
		{
			ParamPassMode passMode = ParamPassMode.VALUE;
			// Accet inout or in as pass mode. NOT BOTH!
			if (this.match(TokenType.INOUT))
			{
				passMode = ParamPassMode.INOUT;
			}
			else if (this.match(TokenType.IN))
			{
				passMode = ParamPassMode.IN;
			}
			ExprIdx argExprIdx = this.expression();
			if (tempList.len() >= Byte::max)
			{
				this.error("Can't have more than 255 arguments");
			}
			// Keep this call's arguments separate from nested calls by using this temp list
			tempList.push({ .exprIdx = argExprIdx, .passMode = passMode });
		} while (this.match(TokenType.COMMA));
	}
	this.consume(TokenType.RIGHT_PAREN, "Expect ')' after arguments.");
	// Nested calls are finished; append our arguments together.
	exprCall.argsStart = (ArgIdx)this.outputAst.args.len();
	this.outputAst.args.add_all(&tempList);
	exprCall.argsEnd = (ArgIdx)this.outputAst.args.len();
}

// ---------- Expressions & precedence ----------

fn ExprIdx Parser.expression(Parser* this)
{
	return this.parse_precedence(Precedence.ASSIGNMENT);
}

fn ExprIdx Parser.new_expr(Parser* this)
{
	debug::@log_parse("new_expr at %s", this.previous.value());
	Span span          = this.span_from_token(this.previous);
	TypeAst targetType = this.parse_base_type_ast();
	// Handling for heap arrays (int[LEN]& or int[LEN]*)
	if (this.match(TokenType.OPEN_BRACKET))
	{
		ExprIdx length = this.expression();
		if (length == NO_IDX) return NO_IDX;

		this.consume(TokenType.CLOSE_BRACKET, "Expected ']' after array length");
		if (this.panicMode) return NO_IDX;

		if (this.match(TokenType.AMPERSAND))
		{
			targetType.arrayStorage = StorageKind.REF_GC;
		}
		else if (this.match(TokenType.STAR))
		{
			targetType.arrayStorage = StorageKind.REF_NOGC;
		}
		else
		{
			this.error("Expected '&' or '*' after array length");
			return NO_IDX;
		}

		Expr expr = { .kind = ExprKind.NEW };
		expr.span = span;
		expr.new = {
			.type = targetType,
			.init = NO_IDX,
			.arraySize = length,
		};
		return this.push_expr_get_idx(&expr);
	}
	// Standard new expression for structs or heap built-ins
	Expr expr = { .kind = ExprKind.NEW };
	expr.span = span;
	expr.new = { .type = targetType, .arraySize = NO_IDX };
	debug::@log_parse("%s, target type: %s", this.current.value(), targetType.arrayStorage);
	this.consume(TokenType.LEFT_BRACE, "Expecting '{' when declaring a new ref type");
	ExprIdx initExpr = this.expression();
	this.consume(TokenType.RIGHT_BRACE, "Expecting '}' when declaring a new ref type");
	expr.new.init = initExpr;
	ExprIdx index = this.push_expr_get_idx(&expr);
	return index;
}

fn ExprIdx Parser.as(Parser* this, ExprIdx lhs)
{
	Span span          = this.span_from_token(this.previous);
	// Parse a type on the RHS of `as` (e.g., "k as float")
	TypeAst targetType = this.parse_type_ast();

	Expr expr = { .kind = ExprKind.CAST };
	expr.cast = { .value = lhs, .targetType = targetType };
	expr.span = span;
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.and(Parser* this, ExprIdx lhs)
{
	Span span   = this.span_from_token(this.previous);
	ExprIdx rhs = this.parse_precedence(Precedence.AND);
	Expr expr   = { .kind = ExprKind.BINARY };
	expr.span = span;
	expr.binary = { .op = BinOp.AND, .lhs = lhs, .rhs = rhs };
	ExprIdx index = this.push_expr_get_idx(&expr);
	return index;
}

fn ExprIdx Parser.or(Parser* this, ExprIdx lhs)
{
	// left operand (bool) is on top
	Span span   = this.span_from_token(this.previous);
	ExprIdx rhs = this.parse_precedence(Precedence.OR);
	Expr expr   = { .kind = ExprKind.BINARY };
	expr.span = span;
	expr.binary = { .op = BinOp.OR, .lhs = lhs, .rhs = rhs };
	ExprIdx index = this.push_expr_get_idx(&expr);
	return index;
}


fn ExprIdx Parser.increment(Parser* this, ExprIdx lhs)
{
	debug::@log_parse("increment at %s", this.previous.value());
	Span span      = this.span_from_token(this.previous);
	Expr rhs       = { .kind = ExprKind.INT, .intLiteral = 1 };
	ExprIdx rhsIdx = this.push_expr_get_idx(&rhs);
	Expr expr      = { .kind = ExprKind.BINARY };
	expr.span = span;
	BinOp op;
	switch (this.previous.tokenType)
	{
		case TokenType.INCREMENT: op = BinOp.ADD;
		case TokenType.DECREMENT: op = BinOp.SUB;
		default:                  unreachable();
	}
	expr.binary = { .op = op, .rhs = rhsIdx, .lhs = lhs };
	ExprIdx incIdx = this.push_expr_get_idx(&expr);

	Expr storeExpr = { .kind = ExprKind.BINARY, .span = span };

	storeExpr.binary = { .op = BinOp.STORE, .rhs = incIdx, .lhs = lhs };
	ExprIdx index = this.push_expr_get_idx(&storeExpr);
	return index;
}

fn ExprIdx Parser.grouping(Parser* this)
{
	ExprIdx rhs = this.expression();
	this.consume(TokenType.RIGHT_PAREN, "Expected ')' after expression");
	return rhs;
}

fn ExprIdx Parser.indexing(Parser* this, ExprIdx lhs)
{
	debug::@log_parse("indexer at %s", this.previous.value());
	Span span     = this.span_from_token(this.previous);
	// Parse the index we're reading, then consume the closing bracket
	ExprIdx index = this.expression();
	Expr expr     = { .kind = ExprKind.INDEXER };
	this.consume(TokenType.CLOSE_BRACKET, "Expected ']' after index value");
	expr.indexer = { .base = lhs, .index = index };
	expr.span = span;
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.number(Parser* this)
{
	debug::@log_parse("number at %s", this.previous.value());
	Expr expr;
	switch (this.previous.tokenType)
	{
		case TokenType.INTEGER:
			int? ival = String.to_int(this.previous.value());
			if (catch notParsable = ival)
			{
				this.error("%s is not an valid int", this.previous.value());
				return NO_IDX;
			}
			expr = { .kind = ExprKind.INT, .intLiteral = ival };
		case TokenType.FLOAT:
			float? fval = String.to_float(this.previous.value());
			if (catch notParsable = fval)
			{
				this.error("%s is not an valid float", this.previous.value());
				return NO_IDX;
			}
			expr = { .kind = ExprKind.FLOAT, .floatLiteral = fval };
		case TokenType.DOUBLE:
			double? dval = String.to_double(this.previous.value());
			if (catch notParsable = dval)
			{
				this.error("%s is not an valid double", this.previous.value());
				return NO_IDX;
			}
			expr = { .kind = ExprKind.DOUBLE, .doubleLiteral = dval };
		default:
			this.error("Unknown numeric type at %s", this.previous.value());
	}
	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.string(Parser* this)
{
	String source   = this.previous.value();
	NameIdx nameIdx = this.push_name_get_idx(source);
	Span exprSpan   = this.span_from_token(this.previous);
	Expr expr       = { .kind = ExprKind.STRING_LITERAL, .stringLiteral = nameIdx, .span = exprSpan };
	ExprIdx exprIdx = this.push_expr_get_idx(&expr);
	return exprIdx;
}

fn ExprIdx Parser.rune(Parser* this)
{
	// Read a rune, the size in bytes will be stored in "bytes".
	sz bytes     = 4;
	Char32? rune = conv::utf8_to_char32(this.previous.value(), &bytes);
	if (catch notParsable = rune)
	{
		this.error("%s is not an valid rune", this.previous.value());
		return NO_IDX;
	}
	Expr expr = { .kind = ExprKind.RUNE, .runeLiteral = rune };

	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.unary(Parser* this)
{
	Span span           = this.span_from_token(this.previous);
	TokenType opTokType = this.previous.tokenType;

	ExprIdx rhsIdx = this.parse_precedence(Precedence.UNARY);
	UnOp opType;

	switch (opTokType)
	{
		case TokenType.MINUS: opType = UnOp.NEG;
		case TokenType.BANG:  opType = UnOp.NOT;
		default:              this.error("Unsupported operator");
	}
	Expr expr = { .kind = ExprKind.UNARY };
	expr.span = span;
	expr.unary = { .op = opType, .rhs = rhsIdx };
	return this.push_expr_get_idx(&expr);
}


fn ExprIdx Parser.binary(Parser* this, ExprIdx lhs)
{
	Span span              = this.span_from_token(this.previous);
	TokenType operatorType = this.previous.tokenType;
	ParseRule* rule        = get_rule(operatorType);
	ExprIdx rhs            = this.parse_precedence((Precedence)(rule.precedence.ordinal + 1));
	BinOp op;

	switch (operatorType)
	{
		case TokenType.PLUS:          op = BinOp.ADD;
		case TokenType.MINUS:         op = BinOp.SUB;
		case TokenType.STAR:          op = BinOp.MUL;
		case TokenType.SLASH:         op = BinOp.DIV;
		case TokenType.BANG_EQUAL:    op = BinOp.NEQ;
		case TokenType.EQUAL_EQUAL:   op = BinOp.EQ;
		case TokenType.GREATER:       op = BinOp.GREATER;
		case TokenType.GREATER_EQUAL: op = BinOp.GREATER_EQ;
		case TokenType.LESS:          op = BinOp.LESS;
		case TokenType.LESS_EQUAL:    op = BinOp.LESS_EQ;
		case TokenType.EQUAL:         op = BinOp.STORE;
		default:                      unreachable();
	}
	Expr expr = { .kind = ExprKind.BINARY };
	expr.span = span;
	expr.binary = { .op = op, .lhs = lhs, .rhs = rhs };
	ExprIdx index = this.push_expr_get_idx(&expr);
	return index;
}

fn ExprIdx Parser.literal_true(Parser* this)
{
	Expr expr = { .kind = ExprKind.BOOL, .boolLiteral = true };
	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.literal_false(Parser* this)
{
	Expr expr = { .kind = ExprKind.BOOL, .boolLiteral = false };
	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

fn ExprIdx Parser.literal_null(Parser* this)
{
	Expr expr = { .kind = ExprKind.NULL };
	expr.span = this.span_from_token(this.previous);
	return this.push_expr_get_idx(&expr);
}

// ---------- Precedence engine ----------

fn ExprIdx Parser.parse_precedence(Parser* this, Precedence precedence)
{
	this.advance();
	PrefixFn prefixRule = get_rule(this.previous.tokenType).prefix;
	if (prefixRule == null)
	{
		this.error("Expected expression");
		return NO_IDX;
	}

	ExprIdx lastIdx = prefixRule(this);

	while (precedence <= get_rule(this.current.tokenType).precedence)
	{
		this.advance();
		InfixFn infixRule = get_rule(this.previous.tokenType).infix;
		lastIdx = infixRule(this, lastIdx);
	}

	return lastIdx;
}
