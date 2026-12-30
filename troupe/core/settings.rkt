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
         setting-set!)

(define current-settings-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "settings.json")))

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
