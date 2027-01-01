#lang racket/base

;; The per-engine default-model reader: Claude Code settings.json (with the
;; ANTHROPIC_MODEL override winning), Codex config.toml, and #f when a config
;; is missing, malformed, or the engine has no readable default.

(require json
         rackunit
         racket/file
         racket/path
         "default-model.rkt")

(define root (make-temporary-file "troupe-default-model-~a" 'directory))

(define claude-file (build-path root "settings.json"))
(define codex-file (build-path root "config.toml"))

(define (write-file path text)
  (make-directory* (path-only path))
  (display-to-file text path #:exists 'replace))

(write-file claude-file #<<JSON
{"model": "claude-sonnet-4.5", "other": 1}
JSON
)
(write-file codex-file #<<TOML
model = "gpt-5-codex"
model_reasoning_effort = "medium"
TOML
)

(parameterize ([current-claude-settings-file claude-file]
               [current-codex-config-file codex-file])

  ;; Claude Code reads the `model` field from settings.json.
  (check-equal? (engine-default-model "claude-code") "claude-sonnet-4.5")
  ;; Codex reads the bare `model = "..."` line from config.toml.
  (check-equal? (engine-default-model "codex") "gpt-5-codex")

  ;; Engines without a readable default report #f.
  (check-false (engine-default-model "zcode"))
  (check-false (engine-default-model "doubao")))

;; ANTHROPIC_MODEL overrides the settings file, matching the engine's own
;; resolution order.
(define old-env (getenv "ANTHROPIC_MODEL"))
(putenv "ANTHROPIC_MODEL" "claude-opus-4")
(parameterize ([current-claude-settings-file claude-file])
  (check-equal? (engine-default-model "claude-code") "claude-opus-4"))
(if old-env (putenv "ANTHROPIC_MODEL" old-env) (putenv "ANTHROPIC_MODEL" ""))

;; A missing or malformed config yields #f, never a guess.
(define missing (build-path root "nope.json"))
(define bad (build-path root "bad.json"))
(write-file bad "{not json")
(parameterize ([current-claude-settings-file missing])
  (check-false (engine-default-model "claude-code")))
(parameterize ([current-claude-settings-file bad])
  (check-false (engine-default-model "claude-code")))

;; The register payload uses symbol keys (legal JSON keys on the Racket
;; side) and string-or-#f values.
(define payload (default-models-payload))
(check-true (andmap symbol? (hash-keys payload)))
(check-true (andmap (lambda (v) (or (string? v) (not v))) (hash-values payload)))

(delete-directory/files root)
