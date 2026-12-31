#lang racket/base

;; Owner preferences the Core needs (whether to notify, quiet hours).
;; One JSON object, string keys, JSON values; read at start, written on
;; change. Unknown keys are kept so a newer page never loses them.

(require json
         racket/file
         racket/path
         racket/string)

(provide current-settings-file
         settings
         setting-ref
         setting-set!
         current-workspace-instructions-file
         workspace-instructions
         set-workspace-instructions!
         workspace-instructions-max-bytes)

(define current-settings-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "settings.json")))

;; The workspace-wide standing text, the global AGENTS.md placed in front of
;; every agent's own instructions. One plain markdown file; absent or empty
;; means no global rules.
(define current-workspace-instructions-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "instructions.md")))

;; The cap on stored text: 64 KB of UTF-8. The HTTP route refuses anything
;; larger before it reaches the file.
(define workspace-instructions-max-bytes (* 64 1024))

(define (workspace-instructions)
  (define file (current-workspace-instructions-file))
  (if (file-exists? file)
      (with-handlers ([exn:fail? (lambda (_) "")])
        (file->string file))
      ""))

(define (set-workspace-instructions! text)
  (define file (current-workspace-instructions-file))
  (define t (or (and (string? text) text) ""))
  (define tmp (path-add-extension file ".tmp"))
  (if (non-empty-string? (string-trim t))
      (begin
        (make-directory* (path-only file))
        (with-output-to-file tmp #:exists 'replace (lambda () (display t)))
        (rename-file-or-directory tmp file #t))
      (when (file-exists? file) (delete-file file)))
  t)

(define stores (make-hash))

(define (settings)
  (define file (current-settings-file))
  (unless (hash-has-key? stores file)
    (hash-set! stores file
               (with-handlers ([exn:fail? (lambda (_) (hasheq))])
                 (define j (and (file-exists? file) (string->jsexpr (file->string file))))
                 (if (hash? j) (for/hasheq ([(k v) (in-hash j)]) (values k v)) (hasheq)))))
  (hash-ref stores file))

(define (setting-ref key [default #f])
  (hash-ref (settings) (string->symbol key)
            (lambda () (hash-ref (settings) key default))))

(define (setting-set! key value)
  (define file (current-settings-file))
  (hash-set! stores file (hash-set (settings) (string->symbol key) value))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (settings)))))
  (rename-file-or-directory tmp file #t)
  value)

;; The wire shape: string keys.
(define (settings-value)
  (for/hash ([(k v) (in-hash (settings))]) (values (symbol->string k) v)))

(provide settings-value)
