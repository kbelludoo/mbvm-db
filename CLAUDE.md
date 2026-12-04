@CLAUDE:3.6.0%cli=claude%lang=nim2.2%runtime=mbvm%mode=solo%engine=mbvm

^claude {
  follow_AGENTS_mbvm!
  global="~/.claude/AGENTS.mbvm"!
  project="./AGENTS.mbvm"!
}

^ops {
  solo_agent_execution!
  language[nim2.2]!
  memory_model[mm_orc]!
  single_ingestion_law!
  mbvm_db_first[mbvm slice <db> <symbol/term> <depth>]!
  never_read_raw_catalogs!
  codebase_mbvm8k2_root!
  context_before_dump!
  nim_checks[nim_check_src/mbvm.nim,nim_c_-r_tests/test_csr.nim,nim_c_-r_tests/test_storage.nim]!
  root_cause_first!
  targeted_minimal_diffs!
  zero_alloc_traversals!
  scratch_buffer_reuse!
  mmap_binary_codecs!
  no_secrets!maskSecret()!
  max_loc_400!
  skills_mandatory!
}

^R0:mbvm_canonical!
^R1:solo_agent_only!
^R8:nim_primary[nim2.2,orc]!
^R10:compiler_as_truth!
^R12:root_cause_first!
^R14:mbvm_slicing!
^R15:mbvm_first!
^R21:mode=strict_solo!
^R22:context_rich=per_project!engine=mbvm!subgraph_slice!codebase_mbvm8k2!full_project_ast_map
