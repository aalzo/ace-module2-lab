# ADR-001: Multi-project Scion Hub isolation for ace-lab alongside boutique

- **Status:** Accepted
- **Requirements:** REQ-003, REQ-004
- **Work items:** —
- **Migrations:** —

## Context

Hosting multiple independent engineering teams on one Scion Hub amortizes control-plane overhead while preserving per-team Git branches, templates, and evaluation isolation.

## Decision

Provision ace-lab (build_branch factory/main) and ace-lab-eval (disjoint orphan eval_branch factory/eval) on the shared Scion Hub with infrastructure.deploy set to none and unified Firestore telemetry into the multi-project Observatory Dashboard.

## Consequences

Zero cross-project workspace bleed, main stays pristine for student lab reuse, and both boutique and ace-lab appear in one executive Observatory view.
