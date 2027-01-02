@GEMINI:SCANNER:3.0.0%lang=nim%runtime=mbvm

^scanner {
  scan_before_commit!
  script[nim check src/mbvm.nim]!
  generate_codebase_mbvm[mbvm build src -o codebase.mbvm8k2]!
  no_verify_prohibited!
  bug_hunt!
  security_audit!
}

^R21:mode=strict_solo!direct_agent_execution_only
