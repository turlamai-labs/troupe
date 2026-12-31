#lang racket/base

;; Per-engine model lists: built-in ids, workspace extensions stored in
;; models.json, duplicates removed and "default" kept first.

(require rackunit
         racket/file
         racket/list
         "../engines/models.rkt")

(define root (make-temporary-file "troupe-models-test-~a" 'directory))
(define models-file (build-path root "models.json"))

(parameterize ([current-models-file models-file])

  ;; Built-in lists are fixed; "default" leads the ones that have it.
  (check-equal? (models-for-engine "claude-code")
                '("default" "sonnet" "opus" "haiku"))
  (check-equal? (models-for-engine "codex")
                '("default" "gpt-5-codex" "gpt-5" "gpt-5-mini"))
  (check-equal? (models-for-engine "zcode") '("default"))
  (check-equal? (models-for-engine "builtin") '())

  ;; Extensions persist to the workspace file and merge with the built-ins.
  (check-equal? (engine-model-extensions "claude-code") '())
  (set-engine-model-extensions! "claude-code" '("sonnet" "extras-fast"))
  (check-equal? (engine-model-extensions "claude-code") '("sonnet" "extras-fast"))

  (define merged (models-for-engine "claude-code"))
  (check-equal? (first merged) "default")
  ;; The built-in sonnet and the extension sonnet collapse to one entry.
  (check-equal? merged '("default" "sonnet" "opus" "haiku" "extras-fast"))
  (check-equal? (remove-duplicates merged) merged)

  ;; An extension added to an engine with no built-ins lists it as stored.
  (set-engine-model-extensions! "ghost" '("ghost-model"))
  (check-equal? (models-for-engine "ghost") '("ghost-model")))

(delete-directory/files root)
