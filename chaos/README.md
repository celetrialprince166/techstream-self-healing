# chaos/

Incident-injection scripts for the self-healing drill (see the `chaos-engineering` skill).
Two bounded, reversible modes: CPU spike (Saturation) and HTTP 500s (Errors). Each prints
start/stop timestamps so the MTTR can be measured in Phase 4.
