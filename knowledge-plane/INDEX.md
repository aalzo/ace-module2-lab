# ACE Module 2 CodeMender Security Guardrail Factory knowledge plane

Read this index before you plan, implement, review, or deploy any work item. Open files through the paths in this
index; never guess a file name (L4). Cite requirement IDs (`REQ-NNN`) and decision IDs (`ADR-NNN`) in work items,
commits, reviews, and evaluation results.

## Where to look

| When you need to | Read |
|---|---|
| Know what to build and how it's accepted | [product/requirements.md](product/requirements.md) |
| Know why the system is built this way | [Decisions](#decisions) |
| Check an API or data contract | [contracts/README.md](contracts/README.md) |
| Review a change | [invariants.md](invariants.md) |
| Understand a domain term | [glossary.md](glossary.md) |
| Follow a project-specific procedure | [playbooks/README.md](playbooks/README.md) |
| Know what is live right now | [state/LIVE.md](state/LIVE.md) |
| Find the backlog | GitHub issues in `aalzo/ace-module2-lab` (`status:*` labels) |

## Learned sources

These files existed in the repository before the factory started. They stay where they are; this index links to them.

- Contracts: [`swagger.yml`](../swagger.yml)
- Guides: [`AGENTS.md`](../AGENTS.md)
- Guides: [`README.md`](../README.md)
- Guides: [`CODEMENDER-LAB.md`](../CODEMENDER-LAB.md)

## Decisions

| ADR | Title | Status | Requirements |
|---|---|---|---|
| [ADR-001](adr/ADR-001-multi-project-scion-hub-isolation-for-ace-lab-alongside-bout.md) | Multi-project Scion Hub isolation for ace-lab alongside boutique | Accepted | REQ-003, REQ-004 |
| [ADR-002](adr/ADR-002-dynamic-codemender-specialist-onboarding-via-add-role-and-ke.md) | Dynamic CodeMender specialist onboarding via add-role and keyless GCE ADC | Accepted | REQ-001, REQ-002, REQ-003 |

## Keep this knowledge plane healthy

- Run `python3 knowledge-plane/kp-check.py` after you change any file here. It fails on broken links, unknown
  `REQ-`/`ADR-` IDs, asymmetric ADR supersession links, and stale superseded constants in `value-registry.json`.
- Add a decision with [adr/_template.md](adr/_template.md), and add a row to the table above. When a new ADR supersedes
  an existing one, list the old ID in `Supersedes:` and mark the old ADR `Status: Superseded by ADR-MMM`.
- Pin canonical numeric or string thresholds in optional `value-registry.json` (`id`, `current`, `superseded`) when
  evolving requirements so `kp-check.py` rejects stale oracle values across active docs and agent instructions.
- Don't put live state in this file. The doc-writer keeps [state/LIVE.md](state/LIVE.md) current (nothing is deployed).
- Don't put evaluation golden datasets here. They belong to the evaluation team.
