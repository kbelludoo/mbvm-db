@AGENTS:CONTEXT:3.2.0%runtime=mbvm%lang=nim%engine=mbvm

^context {
  mbvm_slicing_first[mbvm slice codebase.mbvm8k2 <symbol> <depth>]!
  codebase_mbvm8k2_root!
  compile_via_mbvm[mbvm build src -o codebase.mbvm8k2]!
  dump_via_mbvm[mbvm dump codebase.mbvm8k2]!
  total_coverage_100_percent!
  zero_obsolescence!
  no_hallucination!
  recompile_mbvm_on_change!
}

^R21:mode=strict_solo!direct_agent_execution_only
