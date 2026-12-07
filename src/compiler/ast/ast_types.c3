module compiler::parser;
import common;
import log;
import std::collections::list;

alias NameIdx = int;
alias ExprIdx = int;
alias DeclIdx = int;
alias StmtIdx = int;
alias ArgIdx = int;

const NO_IDX = -1;

enum DeclKind : char
{
	FUNCTION,
	STRUCT,
}
<*
 Used to define where something lives. INLINE: stack, REF_GC: tracked heap, REF_NOGC: untracked heap
*>
enum StorageKind : char
{
	NONE,
	INLINE,
	REF_GC,
	REF_NOGC,
}

struct ProgramAst
{
	ModuleAst[] moduleAsts; // indexed by ModuleID
	List{Decl} declarations;
	List{Stmt} statements; // global statement list indexed by nodes
	List{Expr} expressions; // global expression list indexed by nodes
	List{InternedString} names; // global name list indexed by nodes.
	List{ExprArg} args; // global function argument list
	ProgramSource* source;
}

struct ModuleAst
{
	List{DeclIdx} moduleDeclarations;
	List{StmtIdx} moduleVarDecls;
	List{StmtIdx} moduleImports;
}

struct ParamAst
{
	TypeAst type;
	NameIdx nameIdx;
	Span span;
	ParamPassMode passMode;
}

struct FieldAst
{
	TypeAst type;
	NameIdx nameIdx;
	int idxInFields; // index in the StructDeclAst field list
}

struct TypeAst
{
	Span span;
	NameIdx nameIdx;
	NameIdx qualifier; // NO_IDX for an unqualified type name
	short arraySize; // only used for inline arrays. -1 otherwise
	TokenType tokenType; // INTEGER_T, INT_REF_GC, IDENTIFIER(for struct type)...
	StorageKind referenceStorage; // reference/pointer suffix on a named type
	StorageKind arrayStorage;
}

struct FnDeclAst
{
	TypeAst returnType;
	List{ParamAst} params;
	StmtIdx body;
}

struct MethodDeclAst
{
	TypeAst returnType;
	DeclIdx structIdx;
	List{ParamAst} params;
	NameIdx nameIdx;
	StmtIdx body;
}


struct StructDeclAst
{
	List{FieldAst} fields;
	List{MethodDeclAst} methods;
}

struct Decl
{
	union
	{
		FnDeclAst fnDecl;
		StructDeclAst structDecl;
	}
	Span span;
	NameIdx nameIdx;
	DeclKind kind;
}


enum ExprKind : char
{
	INT,
	FLOAT,
	DOUBLE,
	BOOL,
	NULL,
	RUNE,
	STRING_LITERAL,
	CAST,    // k as float
	VAR,     // identifier
	UNARY,   // -x, !x
	BINARY,  // x + y, x * y, ...
	CALL,    // f(a,b)
	MEMBER,  // a.b
	NEW,     // new
	GROUP,   // (x) optional; often you skip this and just use Span
	THIS,    // used in methods to reference current receiver
	INDEXER, // arr[i]
}

enum BinOp : char (String asStr)
{
	ADD        { "add" },
	SUB        { "sub" },
	MUL        { "mul" },
	DIV        { "div" },
	EQ         { "eq" },
	NEQ        { "noteq" },
	LESS       { "less" },
	LESS_EQ    { "lesseq" },
	GREATER    { "greater" },
	GREATER_EQ { "greatereq" },
	AND        { "and" },
	OR         { "or" },
	STORE      { "store" },
}

enum UnOp : char (String asStr)
{
	NEG { "neg" },
	NOT { "not" },
}


// c3fmt off
struct ExprUnary    { UnOp op;           ExprIdx rhs; }
struct ExprBinary   { BinOp op;          ExprIdx lhs;    		ExprIdx rhs; }
struct ExprCall     { ExprIdx callee;    ArgIdx argsStart;		ArgIdx argsEnd;  ExprIdx memberCaller;}
struct ExprMember   { ExprIdx base;      NameIdx memberIdx; }
struct ExprNew		{ TypeAst type; 	 ExprIdx init;			ExprIdx arraySize; }
struct ExprCast 	{ ExprIdx value;	 TypeAst targetType; }
struct ExprIndexer 	{ ExprIdx base;	 	 ExprIdx index; }
struct ExprArg		{ ExprIdx exprIdx;	 ParamPassMode passMode; }
struct ExprVar		{ NameIdx name;		 NameIdx qualifier;}
// c3fmt on

struct Expr
{
	ExprKind kind;
	Span span;
	union
	{
		// Literals
		int intLiteral;
		uint runeLiteral;
		float floatLiteral;
		double doubleLiteral;
		bool boolLiteral;
		NameIdx stringLiteral;
		ExprVar varExpr;
		// Operation expressions
		ExprUnary unary;
		ExprBinary binary;
		ExprCall call;
		ExprMember member;
		ExprIndexer indexer;
		ExprNew new;
		ExprCast cast;
	}
}


enum StmtKind : char
{
	EXPR, // x;
	ECHO, // echo(x);
	DECL, // T x = expr;
	WHILE,
	IF,
	BLOCK,
	RETURN,
	FOR,  // for(DECL,expr,expr)
	BREAK,
	CONTINUE,
	USE,
}

// c3fmt off
struct VarDeclStmt  { TypeAst type; NameIdx nameIdx;    ExprIdx init;}
struct IfStmt       { ExprIdx cond; StmtIdx thenBlock;  StmtIdx elseBlock; }
struct WhileStmt    { ExprIdx cond; StmtIdx body; }
struct ForStmt    	{ StmtIdx init; ExprIdx cond; 		ExprIdx update; StmtIdx body; }
struct BlockStmt    { List{StmtIdx} stmts; }
struct RetStmt      { ExprIdx value;}
struct UseStmt      { ModuleID moduleId;}
// c3fmt on


struct Stmt
{
	union
	{
		ExprIdx exprStmt;
		ExprIdx echoStmt;
		VarDeclStmt varDecl; // init may be no NO_IDX
		IfStmt ifStmt; // else block might NO_IDX (only if exists)
		WhileStmt whileStmt;
		ForStmt forStmt;
		BlockStmt blockStmt;
		RetStmt retStmt; // value might be NO_IDX ("return;")
		UseStmt useStmt;
	}
	Span span;
	StmtKind kind;
}


fn void ProgramAst.init(ProgramAst* this, sz moduleCount, Allocator allocator)
{
	this.moduleAsts = { };
	this.declarations.init(allocator, 64);
	this.statements.init(allocator, 256);
	this.expressions.init(allocator, 256);
	this.names.init(allocator, 128);
	this.args.init(allocator, 128);
}

fn void ProgramAst.free(ProgramAst* this, Allocator allocator)
{
	foreach (decl : this.declarations)
	{
		if (decl.kind == DeclKind.STRUCT)
		{
			foreach (method : decl.structDecl.methods)
			{
				method.params.free();
			}
			decl.structDecl.methods.free();
			decl.structDecl.fields.free();
		}
		else if (decl.kind == FUNCTION)
		{
			decl.fnDecl.params.free();
		}
	}

	foreach (stmt : this.statements)
	{
		if (stmt.kind == StmtKind.BLOCK)
		{
			stmt.blockStmt.stmts.free();
		}
	}

	this.names.free();
	this.declarations.free();
	this.statements.free();
	this.expressions.free();
	this.args.free();
	free(this.moduleAsts);
}

fn void ProgramAst.print_indent(ProgramAst* this, int indent)
{
	log::log("%*s", indent, " ");
}

fn void ProgramAst.print(ProgramAst* this)
{
	log::logn("------------Printing Generated AST------------");
	foreach (&moduleAst : this.moduleAsts)
	{
		foreach (declIdx : moduleAst.moduleDeclarations)
		{
			this.print_declaration(&this.declarations[declIdx], 0);
		}
		foreach (stmtIdx : moduleAst.moduleImports)
		{
			this.print_statement(&this.statements[stmtIdx], 0);
		}
		foreach (stmtIdx : moduleAst.moduleVarDecls)
		{
			this.print_statement(&this.statements[stmtIdx], 0);
		}
	}
	log::logn("-----------------------------------");
}

fn String ProgramAst.base_type_name(ProgramAst* this, TypeAst* type)
{
	String name = this.names[type.nameIdx].text();
	if (type.qualifier != NO_IDX) name = this.names[type.qualifier].text().tconcat("::").tconcat(name);
	if (type.referenceStorage == StorageKind.REF_GC) name = name.tconcat("&");
	if (type.referenceStorage == StorageKind.REF_NOGC) name = name.tconcat("*");
	return name;
}

fn void ProgramAst.print_declaration(ProgramAst* this, Decl* decl, int indent)
{
	switch (decl.kind)
	{
		case DeclKind.FUNCTION:
			InternedString funcName = this.names[decl.nameIdx];
			String retType = this.base_type_name(&decl.fnDecl.returnType);
			InternedString moduleName = this.source.modules[decl.span.moduleId].name;
			this.print_indent(indent);
			log::log("fn %s::%s(", moduleName.text(), funcName.text());
			foreach (counter, &param : decl.fnDecl.params)
			{
				if (counter > 0) log::log(", ");
				InternedString paramName = this.names[param.nameIdx];
				String paramType         = this.base_type_name(&param.type);
				this.print_pass_mode(param.passMode);
				log::log("<%s> %s", paramType, paramName.text());
			}
			log::logn(") returns <%s>", retType);

			Stmt* stmt = &this.statements[decl.fnDecl.body];
			this.print_statement(stmt, indent + 2);
		case DeclKind.STRUCT:
			InternedString structName = this.names[decl.nameIdx];
			this.print_indent(indent);
			log::logn("struct %s \n{", structName.text());
			foreach (&field : decl.structDecl.fields)
			{
				InternedString fieldName = this.names[field.nameIdx];
				String fieldType         = this.base_type_name(&field.type);
				this.print_indent(indent + 2);
				log::logn("<%s> %s", fieldType, fieldName.text());
			}
			foreach (&method : decl.structDecl.methods)
			{
				InternedString methodName = this.names[method.nameIdx];
				String retType            = this.base_type_name(&method.returnType);
				Decl structAtIdx          = this.declarations[method.structIdx];
				this.print_indent(indent + 2);
				log::log("method <%s> %s (", retType, methodName.text());
				foreach (idx, &param : method.params)
				{
					if (idx > 0) log::log(", ");
					InternedString paramName = this.names[param.nameIdx];
					String paramType         = this.base_type_name(&param.type);
					log::log("<%s> %s", paramType, paramName.text());
				}
				log::logn(") returns <%s>", retType);
				Stmt* stmt = &this.statements[method.body];
				this.print_statement(stmt, indent + 2);
			}
			log::logn("}");
	}
}

fn void ProgramAst.print_pass_mode(ProgramAst* this, ParamPassMode passMode)
{
	switch (passMode)
	{
		case ParamPassMode.IN:    log::log("in ");
		case ParamPassMode.INOUT: log::log("inout ");
		default:                  break;
	}
}

fn void ProgramAst.print_statement(ProgramAst* this, Stmt* stmt, int indent)
{
	switch (stmt.kind)
	{
		case StmtKind.USE:
			this.print_indent(indent);
			ModuleID moduleId = stmt.useStmt.moduleId;
			log::logn("use module: %s (%s);", moduleId, this.source.modules[moduleId].name.text());
		case StmtKind.ECHO:
			this.print_indent(indent);
			log::log("echo ");
			this.print_expression(&this.expressions[stmt.echoStmt]);
			log::logn(";");
		case StmtKind.BREAK:
			this.print_indent(indent);
			log::logn("break;");
		case StmtKind.CONTINUE:
			this.print_indent(indent);
			log::logn("continue;");
		case StmtKind.EXPR:
			this.print_indent(indent);
			this.print_expression(&this.expressions[stmt.exprStmt]);
			log::logn(";");
		case StmtKind.RETURN:
			this.print_indent(indent);
			log::log("return");
			if (stmt.retStmt.value != NO_IDX)
			{
				log::log(" ");
				this.print_expression(&this.expressions[stmt.retStmt.value]);
			}
			log::logn(";");
		case StmtKind.DECL:
			this.print_indent(indent);
			String typeName = this.base_type_name(&stmt.varDecl.type);
			InternedString name = this.names[stmt.varDecl.nameIdx];
			log::log("<%s> %s", typeName, name.text());
			if (stmt.varDecl.type.arrayStorage == StorageKind.INLINE) log::log("[]");
			if (stmt.varDecl.init != NO_IDX)
			{
				log::log(" = ");
				this.print_expression(&this.expressions[stmt.varDecl.init]);
			}
			log::logn(";");
		case StmtKind.IF:
			this.print_indent(indent);
			log::log("if (");
			this.print_expression(&this.expressions[stmt.ifStmt.cond]);
			log::logn(") {");
			this.print_statement(&this.statements[stmt.ifStmt.thenBlock], indent + 2);
			this.print_indent(indent);
			log::logn("}");
			if (stmt.ifStmt.elseBlock != NO_IDX)
			{
				this.print_indent(indent);
				log::logn("else {");
				this.print_statement(&this.statements[stmt.ifStmt.elseBlock], indent + 2);
				this.print_indent(indent);
				log::logn("}");
			}
		case StmtKind.WHILE:
			this.print_indent(indent);
			log::log("while (");
			this.print_expression(&this.expressions[stmt.whileStmt.cond]);
			log::logn(") {");
			this.print_statement(&this.statements[stmt.whileStmt.body], indent + 2);
			this.print_indent(indent);
			log::logn("}");
		case StmtKind.FOR:
			this.print_indent(indent);
			log::log("for (");
			if (stmt.forStmt.init != NO_IDX)
			{
				this.print_statement(&this.statements[stmt.forStmt.init], 0);
			}
			log::log(";");
			if (stmt.forStmt.cond != NO_IDX)
			{
				this.print_expression(&this.expressions[stmt.forStmt.cond]);
			}
			log::log(";");
			if (stmt.forStmt.update != NO_IDX)
			{
				this.print_expression(&this.expressions[stmt.forStmt.update]);
			}
			log::logn(") {");
			this.print_statement(&this.statements[stmt.forStmt.body], indent + 2);
			this.print_indent(indent);
			log::logn("}");
		case StmtKind.BLOCK:
			this.print_indent(indent);
			log::logn("{");
			foreach (childIdx : stmt.blockStmt.stmts)
			{
				this.print_statement(&this.statements[childIdx], indent + 2);
			}
			this.print_indent(indent);
			log::logn("}");

		default:
			this.print_indent(indent);
			log::logn("// stmt not implemented");
	}
}

fn void ProgramAst.print_expression(ProgramAst* this, Expr* expr)
{
	switch (expr.kind)
	{
		case ExprKind.INT:            log::log("<int> %s", expr.intLiteral);
		case ExprKind.FLOAT:          log::log("<float> %s", expr.floatLiteral);
		case ExprKind.DOUBLE:         log::log("<double> %s", expr.doubleLiteral);
		case ExprKind.BOOL:           log::log("<bool> %s", expr.boolLiteral);
		case ExprKind.NULL:           log::log("<null>");
		case ExprKind.STRING_LITERAL: log::log("\"%s\"", this.names[expr.stringLiteral].text());
		case ExprKind.THIS:           log::log("@this");
		case ExprKind.VAR:
			if (expr.varExpr.qualifier != NO_IDX) log::log("%s::", this.names[expr.varExpr.qualifier].text());
			log::log("%s", this.names[expr.varExpr.name].text());
		case ExprKind.CAST:
			log::log("(");
			this.print_expression(&this.expressions[expr.cast.value]);
			log::log(" as %s)", this.names[expr.cast.targetType.nameIdx].text());
		case ExprKind.UNARY:
			log::log("%s", expr.unary.op.asStr);
			this.print_expression(&this.expressions[expr.unary.rhs]);
		case ExprKind.BINARY:
			log::log("(");
			this.print_expression(&this.expressions[expr.binary.lhs]);
			log::log(" %s ", (expr.binary.op.asStr));
			this.print_expression(&this.expressions[expr.binary.rhs]);
			log::log(")");
		case ExprKind.CALL:
			log::log("call ");
			this.print_expression(&this.expressions[expr.call.callee]);
			log::log("(");
			int counter = 0;
			for (sz i = expr.call.argsStart; i < expr.call.argsEnd; i++)
			{
				if (counter > 0) log::log(", ");
				this.print_pass_mode(this.args[i].passMode);
				ExprIdx argExprIdx = this.args[i].exprIdx;
				this.print_expression(&this.expressions[argExprIdx]);
				counter++;
			}
			log::log(")");
		case ExprKind.MEMBER:
			this.print_expression(&this.expressions[expr.member.base]);
			InternedString member = this.names[expr.member.memberIdx];
			log::log(".%s", member.text());
		case ExprKind.NEW:
			String typeName = this.base_type_name(&expr.new.type);
			log::log("new <%s>", typeName);
			if (expr.new.type.arrayStorage != StorageKind.NONE) log::log("[]");
			log::log(" {");
			if (expr.new.init != NO_IDX) this.print_expression(&this.expressions[expr.new.init]);
			log::log("}");
		case ExprKind.GROUP: log::log("(<group>)");
		case ExprKind.INDEXER:
			log::log("@index");
			this.print_expression(&this.expressions[expr.indexer.index]);
			log::log(" of ");
			this.print_expression(&this.expressions[expr.indexer.base]);
		default: log::log("<?expr?>");
	}
}
