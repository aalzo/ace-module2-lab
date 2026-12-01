# ADR-002: Dynamic CodeMender specialist onboarding via add-role and keyless GCE ADC

- **Status:** Accepted
- **Requirements:** REQ-001, REQ-002, REQ-003
- **Work items:** —
- **Migrations:** —

## Context

Standard development teams need a repeatable pattern to onboard a dedicated security remediation agent running Google CodeMender (cm) without managing static service-account keys.

## Decision

Onboard codemender via scion-factory add-role backed by the curated codemender-guardrail skill, container-baked /usr/local/bin/cm authenticated via GCE metadata passthrough ADC (roles/aiplatform.user + roles/serviceusage.serviceUsageConsumer), and cross-family Gemini 4 review.

## Consequences

Teams add autonomous vulnerability remediation in one CLI step with durable audit trails, zero static credentials, and independent cross-family verification.
