"""Read checked Python surface syntax into Articoder forms and display them again."""

import ast
import keyword
from collections.abc import Mapping
from textwrap import dedent

from hy.models import Expression, Integer, List, String, Symbol

from prog_eval import (_Closure, _check_tree, _max_depth, _max_nodes, _max_source,
                       closure_source, read_prog)

_BINARY = {ast.Add: "+", ast.Sub: "-", ast.Mult: "*", ast.Mod: "%", ast.FloorDiv: "//"}
_COMPARE = {ast.Eq: "=", ast.NotEq: "!=", ast.Lt: "<", ast.Gt: ">", ast.LtE: "<=", ast.GtE: ">="}
_INFIX = {"+": "+", "-": "-", "*": "*", "%": "%", "//": "//", "=": "==", "!=": "!=", "<": "<", ">": ">", "<=": "<=", ">=": ">="}
_LITERAL_NAMES = {"True", "False", "None"}
_ESC = "arti_sym_"


def _symbol(name):
    if name.startswith(_ESC):
        try:
            name = bytes.fromhex(name[len(_ESC):]).decode("ascii")
        except (ValueError, UnicodeError) as exc:
            raise ValueError("Invalid escaped Articoder symbol") from exc
    elif name.strip("_"):
        for suffix, mark in (("_bang", "!"), ("_q", "?")):
            if name.endswith(suffix):
                name = name[:-len(suffix)] + mark
                break
        name = name.replace("_", "-")
    return Symbol(name)


def capability_names(caps):
    """Accept Python spellings for host grants and existing Articoder spellings."""
    if not isinstance(caps, Mapping):
        raise TypeError("caps must be a mapping from names to values")
    result = {}
    for key, value in caps.items():
        name = str(_symbol(key)) if isinstance(key, str) and key.isidentifier() else key
        if name in result:
            raise ValueError(f"Duplicate capability spelling: {key}")
        result[name] = value
    return result


def _name(symbol):
    name = str(symbol)
    python_name = name.replace("-", "_")
    if python_name.endswith("!"):
        python_name = python_name[:-1] + "_bang"
    elif python_name.endswith("?"):
        python_name = python_name[:-1] + "_q"
    if (python_name.isidentifier() and not keyword.iskeyword(python_name)
            and not python_name.startswith(_ESC) and _symbol(python_name) == symbol):
        return python_name
    return _ESC + name.encode("ascii").hex()


def _form(tag, *args):
    return Expression([Symbol(tag), *args])


def _reject(node, reason=None):
    reason = reason or f"Unsupported checked Python syntax: {type(node).__name__}"
    raise ValueError(f"{reason} (line {node.lineno})")


def _parse(source, mode):
    if type(source) is not str or len(source) > _max_source:
        raise ValueError(f"Expected Python source within {_max_source} characters")
    try:
        try:
            tree = ast.parse(source.strip() if mode == "eval" else source, mode=mode)
        except IndentationError:
            # Also accept a complete block indented inside a host triple-quoted string.
            tree = ast.parse(dedent(source), mode=mode)
    except (SyntaxError, RecursionError, ValueError) as exc:
        raise ValueError(f"Invalid Python source: {exc}") from exc
    # Bound recursive translation too. CPython's AST adds context and operator
    # nodes. The resulting program is independently checked at the VM's limits.
    todo = [(tree, 0)]
    count = 0
    while todo:
        node, depth = todo.pop()
        count += 1
        if depth > 2 * _max_depth or count > 3 * _max_nodes:
            raise ValueError("Python syntax tree exceeds the checked program limits")
        todo.extend((child, depth + 1) for child in ast.iter_child_nodes(node))
    return tree


def _params(node):
    args = node.args
    if (args.posonlyargs or args.defaults or args.vararg or args.kwonlyargs or args.kwarg
            or any(a.annotation for a in args.args)):
        _reject(node, "Use plain positional parameters")
    return List(_symbol(arg.arg) for arg in args.args)


def _expr(node):
    if isinstance(node, ast.Name):
        return _symbol(node.id)
    if isinstance(node, ast.Constant):
        if node.value is None or type(node.value) is bool:
            return Symbol(str(node.value))
        if type(node.value) is int:
            return Integer(node.value)
        if type(node.value) is str:
            return String(node.value)
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.USub):
        if isinstance(node.operand, ast.Constant) and type(node.operand.value) is int:
            return Integer(-node.operand.value)
    if isinstance(node, ast.Tuple) and not node.elts:
        return Expression([])
    if isinstance(node, ast.List):
        return List(_expr(item) for item in node.elts)
    if isinstance(node, ast.Lambda):
        return _form("fn", _params(node), _expr(node.body))
    if isinstance(node, ast.IfExp):
        return _form("if", _expr(node.test), _expr(node.body), _expr(node.orelse))
    if isinstance(node, ast.BinOp) and type(node.op) in _BINARY:
        return _form(_BINARY[type(node.op)], _expr(node.left), _expr(node.right))
    if isinstance(node, ast.Compare) and len(node.ops) == 1:
        op = type(node.ops[0])
        rhs = node.comparators[0]
        if op in _COMPARE:
            return _form(_COMPARE[op], _expr(node.left), _expr(rhs))
        if op is ast.Is and isinstance(rhs, ast.Constant) and rhs.value is None:
            return _form("nil?", _expr(node.left))
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
        return _form("not", _expr(node.operand))
    if isinstance(node, ast.Subscript):
        return _form("get", _expr(node.value), _expr(node.slice))
    if isinstance(node, ast.Call) and not node.keywords:
        return Expression([_expr(node.func), *map(_expr, node.args)])
    _reject(node)


def _block(stmts, agent, *, returns, depth=1):
    """Compile a sequence. A local assignment scopes over the remaining block."""
    if depth > _max_depth:
        _reject(stmts[0], "Checked block nesting limit exceeded")
    forms = []
    bindings = []
    groups = []
    for i, stmt in enumerate(stmts):
        if isinstance(stmt, ast.FunctionDef) and not agent:
            if stmt.decorator_list or stmt.returns or getattr(stmt, "type_params", ()):
                _reject(stmt, "Use a plain local function definition")
            if forms:
                groups.append((bindings, forms))
                bindings, forms = [], []
            bindings.extend((_symbol(stmt.name), _form("fn", _params(stmt),
                             *_block(stmt.body, False, returns=True, depth=depth + 1))))
        elif isinstance(stmt, ast.Assign):
            if len(stmt.targets) != 1 or not isinstance(stmt.targets[0], ast.Name):
                _reject(stmt, "Assign one lexical name at a time")
            if forms:
                groups.append((bindings, forms))
                bindings, forms = [], []
            bindings.extend((_symbol(stmt.targets[0].id), _expr(stmt.value)))
        elif isinstance(stmt, ast.Expr):
            forms.append(_expr(stmt.value))
        elif isinstance(stmt, ast.Return) and returns and i == len(stmts) - 1:
            forms.append(Symbol("None") if stmt.value is None else _expr(stmt.value))
        elif isinstance(stmt, ast.If) and returns:
            tail = stmts[i + 1:]
            if bool(tail) == bool(stmt.orelse):
                _reject(stmt, "Use returning branches or follow an early return with its alternative")
            arms = []
            for arm in (stmt.body, stmt.orelse or tail):
                body = _block(arm, agent, returns=True, depth=depth + 1)
                arms.append(body[0] if len(body) == 1 else _form("do", *body))
            forms.append(_form("if", _expr(stmt.test), *arms))
            break
        elif (agent and isinstance(stmt, ast.While) and not stmt.orelse
              and isinstance(stmt.test, ast.UnaryOp) and isinstance(stmt.test.op, ast.Not)):
            forms.append(_form("until", _expr(stmt.test.operand), *_block(stmt.body, agent, returns=False, depth=depth + 1)))
        else:
            _reject(stmt)
    if returns and not isinstance(stmts[-1], (ast.Return, ast.If)):
        _reject(stmts[-1], "Finish the checked definition with an explicit return")
    if bindings and not forms:
        _reject(stmts[-1], "A lexical binding needs a body")
    # Rebuild the nested lets from the end, keeping each initializer and
    # preceding effect in source order.
    body = []
    for names, prefix in reversed([*groups, (bindings, forms)]):
        body = prefix + body
        if names:
            body = [_form("let", List(names), *body)]
    return body


def expression(source):
    """Read one Python expression as inert Articoder data (also for guarded edits)."""
    form = _expr(_parse(source, "eval").body)
    _check_tree(form)
    return form


def definition(source):
    """Read one def or @agent def. No Python code from the source is executed."""
    return _definition(_parse(source, "exec"))


def _definition(module):
    if len(module.body) != 1 or not isinstance(module.body[0], ast.FunctionDef):
        raise ValueError("Expected one checked Python function definition")
    fn = module.body[0]
    decorators = fn.decorator_list
    if decorators and not (len(decorators) == 1 and isinstance(decorators[0], ast.Name)
                           and decorators[0].id in {"program", "agent"}):
        _reject(fn, "Only @program and @agent declarations are supported")
    if fn.returns or getattr(fn, "type_params", ()):
        _reject(fn, "Use a plain function signature")
    agent = bool(decorators and decorators[0].id == "agent")
    form = _form("defagent" if agent else "defprog", _symbol(fn.name), _params(fn),
                 *_block(fn.body, agent, returns=True))
    _check_tree(form)
    return form


def _tag(form):
    if isinstance(form, Expression) and form and isinstance(form[0], Symbol):
        return str(form[0])
    return None


def _render(form):
    if isinstance(form, Symbol):
        return str(form) if str(form) in _LITERAL_NAMES else _name(form)
    if isinstance(form, String):
        return repr(str(form))
    if isinstance(form, Integer):
        return str(int(form))
    if isinstance(form, List):
        return "[" + ", ".join(map(_render, form)) + "]"
    if not isinstance(form, Expression):
        raise ValueError("Expected an Articoder form")
    if not form:
        return "()"
    tag = _tag(form)
    args = form[1:]
    if tag in _INFIX and len(args) == 2:
        return f"({_render(args[0])} {_INFIX[tag]} {_render(args[1])})"
    if tag == "not" and len(args) == 1:
        return f"(not {_render(args[0])})"
    if tag == "nil?" and len(args) == 1:
        return f"({_render(args[0])} is None)"
    if tag == "get" and len(args) == 2:
        return f"({_render(args[0])})[{_render(args[1])}]"
    if tag == "if" and len(args) == 3:
        return f"({_render(args[1])} if {_render(args[0])} else {_render(args[2])})"
    if (tag == "fn" and len(args) == 2 and isinstance(args[0], List)
            and all(isinstance(arg, Symbol) for arg in args[0])):
        return f"(lambda {', '.join(map(_name, args[0]))}: {_render(args[1])})"
    return f"({_render(form[0])})({', '.join(map(_render, args))})"


def _pretty(form):
    # Delegate precedence and string escaping to Python's formatter.
    return ast.unparse(ast.parse(_render(form), mode="eval"))


def _body_lines(forms, agent):
    lines = []
    for form in forms[:-1]:
        if agent and _tag(form) == "until" and len(form) >= 3:
            lines.append(f"while not {_pretty(form[1])}:")
            lines.extend("    " + _pretty(step) for step in form[2:])
        else:
            lines.append(_pretty(form))
    last = forms[-1]
    # Only unpack this outer let. Its nested lexical scopes retain their
    # boundaries, even when two consecutive lets could be printed as assignments.
    if _tag(last) == "let" and len(last) >= 3 and last[1] and isinstance(last[1], List):
        bindings = last[1]
        if len(bindings) % 2 == 0 and all(isinstance(n, Symbol) for n in bindings[::2]):
            for name, val in zip(bindings[::2], bindings[1::2]):
                if _tag(val) == "fn" and len(val) >= 3 and isinstance(val[1], List):
                    lines.append(f"def {_name(name)}({', '.join(map(_name, val[1]))}):")
                    lines.extend("    " + line for line in _body_lines(val[2:], False))
                else:
                    lines.append(f"{_name(name)} = {_pretty(val)}")
            lines.extend(_pretty(form) for form in last[2:-1])
            last = last[-1]
    if _tag(last) == "if" and len(last) == 4:
        lines.append(f"if {_pretty(last[1])}:")
        lines.extend("    " + line for line in _body_lines([last[2]], agent))
        lines.extend(_body_lines([last[3]], agent))
    else:
        lines.append("return " + _pretty(last))
    return lines


def python_source(value, name=None):
    """Display a revision or form. Export checked closures with their lexical captures."""
    if type(value) is _Closure and value._name is None:
        checked_name = None if name is None else str(_symbol(name))
        value = read_prog(closure_source(value, checked_name))
    elif name is not None:
        raise ValueError("An export name applies to a returned closure")
    elif hasattr(value, "form"):
        value = value.form
    elif hasattr(value, "agent_form"):
        value = value.agent_form
    tag = _tag(value)
    if tag == "run-plan":
        declarations = [arg for arg in value[1:] if _tag(arg) in {"defprog", "defagent"}]
        names = [decl[1] for decl in declarations]
        if (declarations and len(set(names)) == len(names)
                and not any(arg in names for arg in value[1:] if isinstance(arg, Symbol))):
            call = Expression(arg[1] if _tag(arg) in {"defprog", "defagent"} else arg for arg in value)
            return "\n\n".join([*map(python_source, declarations), _pretty(call)])
    if tag not in {"defprog", "defagent"}:
        return _pretty(value)
    _, name, params, *body = value
    agent = tag == "defagent"
    lines = ["@agent"] if agent else []
    lines.append(f"def {_name(name)}({', '.join(map(_name, params))}):")
    lines.extend("    " + line for line in _body_lines(body, agent))
    return "\n".join(lines)
