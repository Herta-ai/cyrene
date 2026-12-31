name = "herta-ai/cyrene"

version = "0.1.0"

readme = "README.md"

repository = "https://github.com/herta-ai/cyrene"

license = "Apache-2.0"

keywords = [ "ai", "memory", "rag", "mcp", "sqlite", "fts5", "cyrene" ]

description = "Cyrene Personal Edition — Single-binary native MoonBit local AI memory and hybrid RAG engine."

preferred_target = "native"

supported_targets = "-all+native"

import {
  "unmbt/webstd@0.5.0",
  "unmbt/ciallo@0.5.0",
  "unmbt/ciallo-native@0.5.0",
  "unmbt/ciallo-data@0.5.0",
  "unmbt/ciallo-orm@0.5.0",
  "unmbt/ciallo-driver-sqlite@0.5.0",
  "unmbt/ciallo-config@0.5.0",
  "unmbt/ciallo-log@0.5.0",
  "unmbt/ciallo-resilience@0.5.0",
  "unmbt/ciallo-mcp@0.5.0",
  "unmbt/ciallo-testing@0.5.0",
  "unmbt/cac@0.1.3",
  "unmbt/clack@0.4.1",
  "Gelisi/moonsearch@0.9.0",
  "huanguan-Q/roaring@0.1.3",
  "yuxuan-fan/moonmark@0.37.0",
  "bobzhang/yaml@0.1.3",
  "bobzhang/difflib@0.2.3",
  "moonbitlang/regexp@0.3.7",
  "ZSY2221/json_repair@0.5.0",
  "hustcer/fzip@0.10.0",
  "fatedawn/readability@0.2.1",
}
