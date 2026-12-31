///|
/// A single multi-pattern match returned by `AhoCorasick::find_all`.
/// `start` and `end` are 0-based Unicode scalar (`Char`) indices forming the
/// half-open span `[start, end)`.
#derive(Eq, Debug)
pub(all) struct AcMatch {
  pattern_index : Int32
  start : Int32
  end : Int32
}

///|
priv struct AcNode {
  children : Map[Char, Int32]
  mut fail : Int32
  outputs : Array[Int32]
}

///|
/// Pure-MoonBit Aho-Corasick multi-pattern string matching automaton operating
/// over Unicode scalar (`Char`) sequences.
struct AhoCorasick {
  nodes : Array[AcNode]
  pattern_lens : Array[Int32]
}

///|
/// Compile a list of literal patterns into an Aho-Corasick automaton.
/// Empty patterns are ignored (never produce matches), while preserving the
/// original `pattern_index` of all non-empty patterns.
pub fn AhoCorasick::new(patterns : Array[String]) -> AhoCorasick {
  let nodes : Array[AcNode] = [
    { children: Map::Map([]), fail: 0, outputs: [], },
  ]
  let pattern_lens : Array[Int32] = Array::Array(capacity=patterns.length())

  for p_idx in 0..<patterns.length() {
    let p_chars = patterns[p_idx].to_array()
    pattern_lens.push(p_chars.length())
    if p_chars.is_empty() {
      continue
    }
    let mut cur : Int32 = 0
    for c in p_chars {
      match nodes[cur].children.get(c) {
        Some(next_id) => cur = next_id
        None => {
          let next_id = nodes.length()
          nodes.push({ children: Map::Map([]), fail: 0, outputs: [], })
          nodes[cur].children.set(c, next_id)
          cur = next_id
        }
      }
    }
    nodes[cur].outputs.push(p_idx)
  }

  // BFS to build failure links and propagate dictionary suffix outputs.
  let queue : Array[Int32] = []
  let mut q_head : Int32 = 0
  for pair in nodes[0].children.iter() {
    let (_, child_id) = pair
    nodes[child_id].fail = 0
    queue.push(child_id)
  }

  while q_head < queue.length() {
    let u = queue[q_head]
    q_head += 1
    for pair in nodes[u].children.iter() {
      let (ch, v) = pair
      queue.push(v)
      let mut f = nodes[u].fail
      while f != 0 && !nodes[f].children.contains(ch) {
        f = nodes[f].fail
      }
      let fail_target = match nodes[f].children.get(ch) {
        Some(next_id) => next_id
        None => 0
      }
      nodes[v].fail = fail_target
      for out_idx in nodes[fail_target].outputs {
        nodes[v].outputs.push(out_idx)
      }
    }
  }

  { nodes, pattern_lens, }
}

///|
/// Find all occurrences (including overlapping matches) of any compiled pattern
/// in `chars`. Returned spans are half-open `[start, end)` indices into `chars`.
fn AhoCorasick::find_all_chars(
  self : AhoCorasick,
  chars : Array[Char],
) -> Array[AcMatch] {
  let matches : Array[AcMatch] = []
  if self.nodes.is_empty() || chars.is_empty() {
    return matches
  }
  let mut state : Int32 = 0
  for i in 0..<chars.length() {
    let c = chars[i]
    while state != 0 && !self.nodes[state].children.contains(c) {
      state = self.nodes[state].fail
    }
    state = match self.nodes[state].children.get(c) {
      Some(next_id) => next_id
      None => 0
    }
    for p_idx in self.nodes[state].outputs {
      let end = i + 1
      let start = end - self.pattern_lens[p_idx]
      matches.push({ pattern_index: p_idx, start, end, })
    }
  }
  matches
}

///|
/// Find all occurrences (including overlapping matches) of any compiled pattern
/// in `text`. Returned spans are 0-based `Char` indices `[start, end)`.
pub fn AhoCorasick::find_all(
  self : AhoCorasick,
  text : String,
) -> Array[AcMatch] {
  self.find_all_chars(text.to_array())
}
