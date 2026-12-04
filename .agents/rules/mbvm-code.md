@AGENTS:MBVM:3.6.0%lang=nim%mode=solo%engine=mbvm

^mbvm_code {
  agents_only_mbvm!
  skills_only_mbvm!
  mcps_only_mbvm_1line!
  primary_lang=nim!
  memory_model=orc!
  single_ingestion_law!
  mbvm_slicing_first[mbvm slice codebase.mbvm8k2 <symbol> <depth>]!
  codebase_mbvm8k2_root!
  solo_agent_only!
  compiler_as_truth!
  zero_alloc_csr!
  scratch_buffer_reuse!
  root_cause_first!
  targeted_minimal_diffs!
  no_import_cycles!
}

^mbvm_workflow {
  phases=[plan,reproduce_test,implement,nim_check,test,compile_mbvm,dump_mbvm,commit]
  tools=[nim c,nim check,mbvm slice,mbvm build,mbvm dump,git commit]
  enforcement=[mbvm_first,codebase_mbvm8k2_required,compiler_driven_feedback]
}

^R21:mode=strict_solo!direct_agent_execution_only
