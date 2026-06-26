# CLAUDE.md

This project's full operating contract lives in **AGENTS.md**, and the task brief +
start instructions live in **NEXT-LAB.md**. Read AGENTS.md first, then NEXT-LAB.md,
before doing any work. AGENTS.md defines the project, the prime directives, and
(critically) the **skill routing table** that tells you which skill to invoke automatically.

@AGENTS.md

## Quick reminder
- Skills in `.claude/skills/` are invoked **proactively** based on AGENTS.md §4.
- Subagents in `.claude/agents/` handle focused infra / observability / docs / review work.
- Every phase ends with screenshots + a tutorial chapter, then a teardown note.
- Self-healing must be **proven** (real incident → automatic recovery) and the **MTTR
  measured**. Never leave EC2/ASG, the ALB, the monitoring instance, or **DevOps Guru**
  running silently — always offer the teardown.
