#lang racket/base

;; Selectable model ids per engine. Built-in lists come from the engine
;; itself; a workspace can extend them with extra ids stored in
;; `workspaces/<ws>/models.json`, a hash of engine id to a list of model
;; ids. The model selection is per agent (agent-model), so this module
;; only lists what each engine currently exposes.

(provide current-models-file
         models-for-engine
         engine-model-extensions
         set-engine-model-extensions!)

(require json
         racket/file
         racket/list
         racket/path
         racket/string)

(define built-in-models
  (hash "claude-code" '("default" "sonnet" "opus" "haiku")
        "codex" '("default" "gpt-5-codex" "gpt-5" "gpt-5-mini")
        "zcode" '("default")
        "doubao" '("default")
        "antigravity" '("default")
        "builtin" '()))

;; Where the workspace extensions live; a parameter so tests point it at
;; a temp file, the same way the other per-workspace files are bound.
(define current-models-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "models.json")))

(define (read-extensions)
  (define file (current-models-file))
  (if (not (file-exists? file))
      (hash)
      (with-handlers ([exn:fail:read? (lambda (_) (hash))])
        (define data (call-with-input-file file read-json))
        (if (hash? data) data (hash)))))

(define (write-extensions data)
  (define file (current-models-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string data))))
  (rename-file-or-directory tmp file #t))

;; Extra ids the workspace added for one engine, as stored on disk.
(define (engine-model-extensions engine-id)
  (define value (hash-ref (read-extensions) (string->symbol engine-id) #f))
  (if (list? value)
      (filter string? value)
      '()))

;; Replaces the workspace extension list for one engine.
(define (set-engine-model-extensions! engine-id models)
  (define data (read-extensions))
  (define clean (filter string? models))
  (define next (hash-set data (string->symbol engine-id) clean))
  (write-extensions next)
  clean)

;; Built-in ids plus workspace extensions, duplicates removed and
;; "default" kept first when present.
(define (models-for-engine engine-id)
  (define builtin (hash-ref built-in-models engine-id '()))
  (define extensions (engine-model-extensions engine-id))
  (define combined (append builtin extensions))
  (define default? (member "default" combined))
  (define rest (remove "default" (remove-duplicates combined)))
  (append (if default? '("default") '()) rest))
