#lang racket/base

;; The model each installed engine is set to use by its own default: what
;; the engine would pick when the agent does not name a model. The node
;; reads this once per heartbeat and reports it in the register/poll
;; payload, so the hub can label the choice "Engine default (current X)".
;;
;; Each reader is best effort: a missing, unreadable or malformed config
;; yields #f, which the page shows as no current model rather than a guess.
;; Paths are parameters so tests can point them at a temporary file.

(provide current-claude-settings-file
         current-codex-config-file
         engine-default-model
         default-models-payload)

(require json
         racket/file
         racket/path
         racket/string
         "registry.rkt")

;; Overridable config locations; #f means the real per-user path.
(define current-claude-settings-file (make-parameter #f))
(define current-codex-config-file (make-parameter #f))

(define (home) (find-system-path 'home-dir))

(define (claude-settings-path)
  (or (current-claude-settings-file)
      (build-path (home) ".claude" "settings.json")))

(define (codex-config-path)
  (or (current-codex-config-file)
      (build-path (home) ".codex" "config.toml")))

;; A non-empty trimmed JSON string field, or #f when the file is missing,
;; cannot be read, or the field is not a string.
(define (read-json-string path key)
  (and (file-exists? path)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (call-with-input-file path read-json))
         (and (hash? j)
              (let ([v (hash-ref j key #f)])
                (and (string? v) (non-empty-string? (string-trim v))
                     (string-trim v)))))))

;; A bare `model = "..."` line from a TOML config, or #f.
(define (read-toml-model path)
  (and (file-exists? path)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define text (file->string path #:mode 'text))
         (define m (regexp-match #px"^model\\s*=\\s*\"([^\"]+)\"" text))
         (and m (non-empty-string? (cadr m)) (string-trim (cadr m))))))

;; Claude Code: ANTHROPIC_MODEL overrides the settings file, matching the
;; engine's own resolution order.
(define (claude-code-model)
  (define env (getenv "ANTHROPIC_MODEL"))
  (cond [(and env (non-empty-string? (string-trim env))) (string-trim env)]
        [else (read-json-string (claude-settings-path) 'model)]))

(define (codex-model) (read-toml-model (codex-config-path)))

;; The current default model for one engine id, or #f when it cannot be
;; read. Engines without a readable default config report #f by design.
(define (engine-default-model id)
  (case id
    [("claude-code") (claude-code-model)]
    [("codex") (codex-model)]
    [else #f]))

;; The register/poll payload: engine id -> model string or #f, one entry
;; per registry engine.
(define (default-models-payload)
  (for/hasheq ([e (in-list engines)])
    (values (string->symbol (engine-id e)) (engine-default-model (engine-id e)))))
