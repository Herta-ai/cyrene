///|
/// Logical document category stored in the `files.doc_kind` column.
#derive(Eq, Debug)
pub(all) enum DocKind {
  CoreMemory
  Episodic
  Semantic
  Resource
  Skill
}

///|
pub fn DocKind::to_string(self : DocKind) -> String {
  match self {
    CoreMemory => "core_memory"
    Episodic => "episodic"
    Semantic => "semantic"
    Resource => "resource"
    Skill => "skill"
  }
}

///|
pub fn DocKind::from_string(s : String) -> DocKind? {
  match s.trim().to_owned().to_lower() {
    "core_memory" => Some(CoreMemory)
    "episodic" => Some(Episodic)
    "semantic" => Some(Semantic)
    "resource" => Some(Resource)
    "skill" => Some(Skill)
    _ => None
  }
}

///|
pub impl Show for DocKind with fn output(self, logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
/// Provenance of a memory or mounted document (`files.origin`).
#derive(Eq, Debug)
pub(all) enum Origin {
  AgentRemember
  ResourceMount
  WebImport
  DreamDerived
}

///|
pub fn Origin::to_string(self : Origin) -> String {
  match self {
    AgentRemember => "agent_remember"
    ResourceMount => "resource_mount"
    WebImport => "web_import"
    DreamDerived => "dream_derived"
  }
}

///|
pub fn Origin::from_string(s : String) -> Origin? {
  match s.trim().to_owned().to_lower() {
    "agent_remember" => Some(AgentRemember)
    "resource_mount" => Some(ResourceMount)
    "web_import" => Some(WebImport)
    "dream_derived" => Some(DreamDerived)
    _ => None
  }
}

///|
pub impl Show for Origin with fn output(self, logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
/// Trust tier controlling authority weighting (`files.trust_class`).
#derive(Eq, Debug)
pub(all) enum TrustClass {
  OperatorAuthored
  ModelGenerated
  ToolResult
}

///|
pub fn TrustClass::to_string(self : TrustClass) -> String {
  match self {
    OperatorAuthored => "operator_authored"
    ModelGenerated => "model_generated"
    ToolResult => "tool_result"
  }
}

///|
pub fn TrustClass::from_string(s : String) -> TrustClass? {
  match s.trim().to_owned().to_lower() {
    "operator_authored" => Some(OperatorAuthored)
    "model_generated" => Some(ModelGenerated)
    "tool_result" => Some(ToolResult)
    _ => None
  }
}

///|
pub fn TrustClass::trust_weight(self : TrustClass) -> Double {
  match self {
    OperatorAuthored => 1.0
    ModelGenerated => 1.0
    ToolResult => 0.85
  }
}

///|
pub impl Show for TrustClass with fn output(self, logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
/// Explicit graph edge type stored in `edges.rel_type`.
#derive(Eq, Debug)
pub(all) enum RelationType {
  Wikilink
  Supersedes
  Fixes
  PartiallySupersededBy
  Contradicts
  RelatesTo
}

///|
pub fn RelationType::to_string(self : RelationType) -> String {
  match self {
    Wikilink => "wikilink"
    Supersedes => "supersedes"
    Fixes => "fixes"
    PartiallySupersededBy => "partially_superseded_by"
    Contradicts => "contradicts"
    RelatesTo => "relates_to"
  }
}

///|
pub fn RelationType::from_string(s : String) -> RelationType? {
  match s.trim().to_owned().to_lower() {
    "wikilink" => Some(Wikilink)
    "supersedes" => Some(Supersedes)
    "fixes" => Some(Fixes)
    "partially_superseded_by" => Some(PartiallySupersededBy)
    "contradicts" => Some(Contradicts)
    "relates_to" => Some(RelatesTo)
    _ => None
  }
}

///|
/// Returns `true` for undirected/symmetric relations (`Contradicts` and `RelatesTo`).
pub fn RelationType::is_symmetric(self : RelationType) -> Bool {
  match self {
    Contradicts | RelatesTo => true
    Wikilink | Supersedes | Fixes | PartiallySupersededBy => false
  }
}

///|
pub impl Show for RelationType with fn output(self, logger) -> Unit {
  logger.write_string(self.to_string())
}

///|
/// Structured relationship entry declared inside YAML frontmatter `links`.
#derive(Eq, Debug)
pub(all) struct FrontmatterLink {
  rel : String
  target : String
  detail : String
}

///|
/// Typed YAML 1.2 frontmatter metadata for Cyrene Markdown documents.
#derive(Eq, Debug)
pub(all) struct Frontmatter {
  summary : String
  category : String?
  doc_kind : DocKind?
  entities : Array[String]
  links : Array[FrontmatterLink]
  pinned : Bool
  created_at : String?
  valid_from : Int64?
  superseded_at : Int64?
  superseded_by : String?
  extra : Map[String, String]
}

///|
pub fn Frontmatter::empty() -> Frontmatter {
  {
    summary: "",
    category: None,
    doc_kind: None,
    entities: [],
    links: [],
    pinned: false,
    created_at: None,
    valid_from: None,
    superseded_at: None,
    superseded_by: None,
    extra: Map([]),
  }
}
