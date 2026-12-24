# Contributing

Troupe follows the TurLamAI family workflow (`tlai-product`). In short:

- Business rules go in `troupe/core/`; interfaces only render and collect input.
- Every use case is one operation in the table; adapters stay thin.
- Design and UI changes start from `design/DESIGN.md` and the prototype.
- Pull requests run `ci.yml`; it must be green before merge.

Commit messages: a short imperative subject; the body explains why.
