#lang racket/base

;; Troupe version — the one place the engine reads its version. The root
;; VERSION file and the top CHANGELOG section must hold the same value;
;; scripts/check-release-version.sh enforces that in CI.

(provide app-version)

(define app-version "0.1.0")
