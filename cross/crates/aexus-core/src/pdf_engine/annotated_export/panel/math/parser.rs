//! Bounded parser for the same offline TeX subset as MindMapCore.MathTypesetter.
//! Commands the native renderer does not know are kept visible as source text.
use super::Face;

pub(super) enum Node {
    Empty,
    Text(String, bool),
    Op(String),
    Large(String),
    Function(String),
    Space(f64),
    Sequence(Vec<Node>),
    Fraction(Box<Node>, Box<Node>),
    Root(Box<Node>, Option<Box<Node>>),
    Scripts { base: Box<Node>, lower: Option<Box<Node>>, upper: Option<Box<Node>>, limits: bool },
    Styled(Box<Node>, Face),
    Accent(Box<Node>, String),
    Delimited(String, Box<Node>, String),
}

fn sequence_node(mut nodes: Vec<Node>) -> Node {
    match nodes.len() {
        0 => Node::Empty,
        1 => nodes.pop().unwrap_or(Node::Empty),
        _ => Node::Sequence(nodes),
    }
}

// Coalesce adjacent compatible text after parsing scripts, so a subscript on the
// last letter of a word remains attached to that letter.
fn push_node(nodes: &mut Vec<Node>, next: Node) {
    if let Node::Text(text, upright) = &next {
        if let Some(Node::Text(previous, previous_upright)) = nodes.last_mut() {
            if *upright == *previous_upright {
                previous.push_str(text);
                return;
            }
        }
    }
    nodes.push(next);
}

fn script(nodes: Vec<Node>) -> Option<Box<Node>> {
    if nodes.is_empty() { None } else { Some(Box::new(sequence_node(nodes))) }
}

pub(super) fn parse(source: &str) -> Node {
    let mut input = source.trim();
    for (open, close) in [("$$","$$"), ("$","$"), (r"\(",r"\)"), (r"\[",r"\]")] {
        if let Some(inner) = input.strip_prefix(open).and_then(|s| s.strip_suffix(close)) {
            input = inner;
            break;
        }
    }
    let mut chars: Vec<char> = input.chars().take(4097).collect();
    if chars.len() > 4096 { chars[4096] = '…'; }
    Parser { chars, pos: 0 }.sequence(0, None, None, false)
}

struct Parser { chars: Vec<char>, pos: usize }

impl Parser {
    fn current(&self) -> Option<char> { self.chars.get(self.pos).copied() }
    fn take(&mut self) -> Option<char> {
        let value = self.current()?;
        self.pos += 1;
        Some(value)
    }
    fn skip_spaces(&mut self) {
        while self.current().is_some_and(char::is_whitespace) { self.pos += 1; }
    }
    fn ahead(&self, name: &str) -> bool {
        if self.current() != Some('\\') { return false; }
        let mut ahead = self.chars[self.pos + 1..].iter().copied();
        name.chars().all(|ch| ahead.next() == Some(ch))
            && !ahead.next().is_some_and(|ch| ch.is_ascii_alphabetic())
    }
    fn command(&mut self) -> String {
        self.pos += 1;
        let start = self.pos;
        while self.current().is_some_and(|ch| ch.is_ascii_alphabetic()) { self.pos += 1; }
        if self.pos == start { self.take(); }
        self.chars[start..self.pos].iter().collect()
    }
    fn boundary(&self, end: Option<char>, right: bool) -> bool {
        self.current().is_none() || self.current()==Some('}') || self.current()==end || (right && self.ahead("right"))
    }
    fn literal(&mut self, end: Option<char>, consume: bool, right: bool) -> Node {
        let start = self.pos;
        while !self.boundary(end, right) { self.pos += 1; }
        let text = self.chars[start..self.pos].iter().collect();
        if consume && end.is_some() && self.current()==end { self.pos += 1; }
        Node::Text(text, true)
    }
    fn sequence(&mut self, depth: usize, end: Option<char>, outer: Option<char>, right: bool) -> Node {
        let boundary = end.or(outer);
        if depth >= 64 { return self.literal(boundary, end.is_some(), right); }
        let mut nodes = Vec::new();
        while let Some(c) = self.current() {
            if Some(c)==end { self.pos += 1; break; }
            if Some(c)==outer || (right && (c=='}' || self.ahead("right"))) { break; }
            if c.is_whitespace() { self.pos += 1; continue; }
            let start = self.pos;
            let mut base = self.atom(depth + 1, boundary, right);
            if self.pos==start {
                // A malformed delimiter at the depth limit still has to consume a token.
                self.pos+=1;
                base=Node::Text(c.to_string(),true);
            }
            let (mut lower, mut upper) = (Vec::new(), Vec::new());
            let mut limits = false;
            loop {
                self.skip_spaces();
                if self.ahead("limits") || self.ahead("nolimits") {
                    limits = self.command()=="limits";
                    continue;
                }
                let Some(marker @ ('_' | '^')) = self.current() else { break; };
                self.pos += 1;
                let node = self.required(depth + 1, boundary, right);
                push_node(if marker=='_' { &mut lower } else { &mut upper }, node);
            }
            if !lower.is_empty() || !upper.is_empty() {
                base = Node::Scripts {base: Box::new(base), lower: script(lower), upper: script(upper), limits};
            }
            push_node(&mut nodes, base);
        }
        sequence_node(nodes)
    }

    fn required(&mut self, depth: usize, end: Option<char>, right: bool) -> Node {
        self.skip_spaces();
        if self.boundary(end, right) { Node::Text("?".into(), true) }
        else { self.atom(depth + 1, end, right) }
    }

    fn atom(&mut self, depth: usize, end: Option<char>, right: bool) -> Node {
        if depth >= 64 { return self.literal(end.or(Some('}')), false, right); }
        let Some(c) = self.current() else { return Node::Empty; };
        if c=='{' { self.pos += 1; return self.sequence(depth + 1, Some('}'), None, false); }
        if c!='\\' {
            self.pos += 1;
            return if "+−-=<>±∓×÷∈∉≤≥≈≠".contains(c) {
                Node::Op(if c=='-' { "−".into() } else { c.to_string() })
            } else { Node::Text(c.to_string(), !c.is_alphabetic()) };
        }
        let name = self.command();
        match name.as_str() {
            "frac" | "dfrac" | "tfrac" => {
                let a = self.required(depth+1, end, right);
                let b = self.required(depth+1, end, right);
                Node::Fraction(Box::new(a), Box::new(b))
            }
            "sqrt" => {
                self.skip_spaces();
                let degree = if self.current()==Some('[') {
                    self.pos += 1;
                    Some(Box::new(self.sequence(depth+1, Some(']'), end, right)))
                } else { None };
                Node::Root(Box::new(self.required(depth+1, end, right)), degree)
            }
            "left" => {
                let lhs = self.delimiter(right);
                let body = self.sequence(depth+1, None, end, true);
                let rhs = if self.ahead("right") { self.command(); self.delimiter(right) } else { String::new() };
                Node::Delimited(lhs, Box::new(body), rhs)
            }
            "right" | "big" | "Big" | "bigg" | "Bigg" | "bigl" | "bigr" => Node::Text(self.delimiter(right), true),
            "text" | "textrm" | "operatorname" => Node::Text(self.raw_text(end, right), true),
            "mathrm" | "mathnormal" | "mathit" | "mathbf" | "mathsf" | "mathtt" | "boldsymbol" => {
                let face = match name.as_str() {
                    "mathbf" | "boldsymbol" => Face::MathBold,
                    "mathtt" => Face::Code,
                    "mathsf" => Face::Regular,
                    "mathit" | "mathnormal" => Face::MathItalic,
                    _ => Face::Math,
                };
                Node::Styled(Box::new(self.required(depth+1,end,right)), face)
            }
            "overline" | "bar" | "underline" | "hat" | "widehat" | "vec" | "overrightarrow" =>
                Node::Accent(Box::new(self.required(depth+1,end,right)), name),
            "sum" | "prod" | "coprod" | "int" | "iint" | "iiint" | "oint" | "bigcup" | "bigcap" =>
                Node::Large(symbol(&name).unwrap_or(&name).to_owned()),
            "sin" | "cos" | "tan" | "cot" | "sec" | "csc" | "arcsin" | "arccos" | "arctan" |
            "sinh" | "cosh" | "tanh" | "log" | "ln" | "exp" | "lim" | "max" | "min" | "sup" |
            "inf" | "det" | "gcd" => Node::Function(name),
            "," | "thinspace" => Node::Space(1./6.),
            ":" | "medspace" => Node::Space(2./9.),
            ";" | "thickspace" => Node::Space(5./18.),
            "!" | "negthinspace" => Node::Space(-1./6.),
            "quad" => Node::Space(1.), "qquad" => Node::Space(2.),
            " " | "enspace" | "enskip" | "\\" => Node::Space(0.5),
            "{" | "}" | "_" | "^" | "%" | "#" | "$" | "&" | "|" => Node::Text(name, true),
            "displaystyle" | "textstyle" | "scriptstyle" | "scriptscriptstyle" | "limits" | "nolimits" => Node::Empty,
            _ => match symbol(&name) {
                Some(value) if operator(&name) => Node::Op(value.into()),
                Some(value) => Node::Text(value.into(), !greek(&name)),
                None => Node::Text(format!(r"\{name}"), true),
            },
        }
    }

    fn delimiter(&mut self, right: bool) -> String {
        self.skip_spaces();
        if self.current()==Some('}') || (right && self.ahead("right")) { return String::new(); }
        if self.current()==Some('\\') {
            let name = self.command();
            return match symbol(&name) {
                Some(s) => s.into(),
                None if matches!(name.as_str(), "{" | "}" | "|" | "\\") => name,
                None => format!(r"\{name}"),
            };
        }
        self.take().filter(|c| *c!='.').map(|c| c.to_string()).unwrap_or_default()
    }

    fn raw_text(&mut self, end: Option<char>, right: bool) -> String {
        self.skip_spaces();
        if self.boundary(end,right) { return "?".into(); }
        if self.current()!=Some('{') {
            if self.current()==Some('\\') {
                let name=self.command();
                return if matches!(name.as_str(),"{"|"}"|"_"|"^"|"%"|"#"|"$"|"&"|"|"|"\\"|" ") { name }
                else { format!(r"\{name}") };
            }
            return self.take().map(|c|c.to_string()).unwrap_or_default();
        }
        self.pos+=1;
        let mut depth=1;
        let mut output=String::new();
        while let Some(ch)=self.take() {
            match ch {
                '\\' if self.current().is_some_and(|c|"{}_%#$&\\ ".contains(c)) => {
                    if let Some(next)=self.take() { output.push(next); }
                }
                '{' => depth+=1,
                '}' => { depth-=1; if depth==0 { break; } }
                _ => output.push(ch),
            }
        }
        output
    }
}

fn operator(name:&str)->bool { matches!(name, "pm" | "mp" | "times" | "div" | "cdot" | "ast" | "circ" | "bullet" | "le" | "leq" | "ge" | "geq" | "ne" | "neq" | "approx" | "sim" | "simeq" | "equiv" | "propto" | "in" | "notin" | "ni" | "subset" | "subseteq" | "supset" | "supseteq" | "cup" | "cap" | "land" | "lor" | "to" | "rightarrow" | "leftarrow" | "leftrightarrow" | "Rightarrow" | "Leftarrow" | "Leftrightarrow" | "mapsto" | "perp" | "parallel") }
fn greek(name:&str)->bool { matches!(name, "alpha" | "beta" | "gamma" | "delta" | "epsilon" | "varepsilon" | "zeta" | "eta" | "theta" | "vartheta" | "iota" | "kappa" | "lambda" | "mu" | "nu" | "xi" | "omicron" | "pi" | "varpi" | "rho" | "varrho" | "sigma" | "varsigma" | "tau" | "upsilon" | "phi" | "varphi" | "chi" | "psi" | "omega") }

fn symbol(name:&str)->Option<&'static str> {
    Some(match name {
        "alpha" => "α",
        "beta" => "β",
        "gamma" => "γ",
        "delta" => "δ",
        "epsilon" => "ϵ",
        "varepsilon" => "ε",
        "zeta" => "ζ",
        "eta" => "η",
        "theta" => "θ",
        "vartheta" => "ϑ",
        "iota" => "ι",
        "kappa" => "κ",
        "lambda" => "λ",
        "mu" => "μ",
        "nu" => "ν",
        "xi" => "ξ",
        "omicron" => "ο",
        "pi" => "π",
        "varpi" => "ϖ",
        "rho" => "ρ",
        "varrho" => "ϱ",
        "sigma" => "σ",
        "varsigma" => "ς",
        "tau" => "τ",
        "upsilon" => "υ",
        "phi" => "ϕ",
        "varphi" => "φ",
        "chi" => "χ",
        "psi" => "ψ",
        "omega" => "ω",
        "Gamma" => "Γ",
        "Delta" => "Δ",
        "Theta" => "Θ",
        "Lambda" => "Λ",
        "Xi" => "Ξ",
        "Pi" => "Π",
        "Sigma" => "Σ",
        "Upsilon" => "Υ",
        "Phi" => "Φ",
        "Psi" => "Ψ",
        "Omega" => "Ω",
        "pm" => "±",
        "mp" => "∓",
        "times" => "×",
        "div" => "÷",
        "cdot" => "·",
        "ast" => "∗",
        "circ" => "∘",
        "bullet" => "•",
        "le" | "leq" => "≤",
        "ge" | "geq" => "≥",
        "ne" | "neq" => "≠",
        "approx" => "≈",
        "sim" => "∼",
        "simeq" => "≃",
        "equiv" => "≡",
        "propto" => "∝",
        "in" => "∈",
        "notin" => "∉",
        "ni" => "∋",
        "subset" => "⊂",
        "subseteq" => "⊆",
        "supset" => "⊃",
        "supseteq" => "⊇",
        "cup" => "∪",
        "cap" => "∩",
        "land" => "∧",
        "lor" => "∨",
        "neg" => "¬",
        "forall" => "∀",
        "exists" => "∃",
        "emptyset" | "varnothing" => "∅",
        "to" | "rightarrow" => "→",
        "leftarrow" => "←",
        "leftrightarrow" => "↔",
        "Rightarrow" => "⇒",
        "Leftarrow" => "⇐",
        "Leftrightarrow" => "⇔",
        "mapsto" => "↦",
        "infty" => "∞",
        "partial" => "∂",
        "nabla" => "∇",
        "ell" => "ℓ",
        "hbar" => "ℏ",
        "Re" => "ℜ",
        "Im" => "ℑ",
        "aleph" => "ℵ",
        "sum" => "∑",
        "prod" => "∏",
        "coprod" => "∐",
        "int" => "∫",
        "iint" => "∬",
        "iiint" => "∭",
        "oint" => "∮",
        "bigcup" => "⋃",
        "bigcap" => "⋂",
        "ldots" | "dots" => "…",
        "cdots" => "⋯",
        "vdots" => "⋮",
        "ddots" => "⋱",
        "langle" => "⟨",
        "rangle" => "⟩",
        "lceil" => "⌈",
        "rceil" => "⌉",
        "lfloor" => "⌊",
        "rfloor" => "⌋",
        "vert" | "lvert" | "rvert" => "|",
        "Vert" | "lVert" | "rVert" => "‖",
        "perp" => "⊥",
        "parallel" => "∥",
        "degree" => "°",
        "lbrace" => "{",
        "rbrace" => "}",
        "lbrack" => "[",
        "rbrack" => "]",
        "backslash" => "\\",
        _ => return None,
    })
}
