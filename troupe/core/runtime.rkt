#lang racket/base

;; The runtimes a node machine offers: Racket, Python and Node. A runtime
;; is reported only when its program resolves on PATH and answers
;; --version within a short timeout; the node never installs anything.
;; The hub stores the reported versions, and a skill can name the runtimes
;; its scripts need, so a node that lacks one refuses the turn up front
;; instead of starting an engine that cannot run the skill.

(provide detect-runtimes
         runtime-order
         runtime-known?
         runtime-label
         runtime-version)

(require racket/list
         racket/port
         racket/string)

(define version-timeout 3)

;; Known runtimes, in the order the interface lists them.
(define runtime-order '(racket python node))

(define runtime-labels '((racket . "Racket") (python . "Python") (node . "Node")))

(define (runtime-known? r) (member r runtime-order))

(define (runtime->symbol r)
  (if (string? r) (string->symbol r) r))

;; Display label for a runtime: the fixed names, else a title-cased
;; fallback for a runtime a newer skill declares and this build does not
;; know yet.
(define (runtime-label r)
  (define found (assoc (runtime->symbol r) runtime-labels))
  (if found
      (cdr found)
      (string-titlecase (if (symbol? r) (symbol->string r) (or r "")))))

;; Program candidates per runtime, tried in order. On Windows npm writes
;; an extensionless shim CreateProcess cannot run, so the executable
;; extensions are tried the same way the engine registry does.
(define runtime-programs
  '((racket . ("racket"))
    (python . ("python3" "python"))
    (node . ("node"))))

(define (windows?) (eq? (system-type 'os) 'windows))

(define (find-program names)
  (for/or ([n (in-list names)])
    (define candidates
      (if (windows?)
          (list (string-append n ".exe") (string-append n ".cmd") (string-append n ".bat") n)
          (list n)))
    (for/or ([c (in-list candidates)])
      (define p (find-executable-path c))
      (and p (path->string p)))))

;; The trimmed stdout of a --version run, or #f when the program cannot
;; start or does not answer in time. Stderr is discarded the way the
;; engine status probe does.
(define (version-line cmd)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define-values (p out _in _err) (apply subprocess #f #f #f cmd))
    (close-output-port _in)
    (define result (make-channel))
    (define reader (thread (lambda ()
                              (with-handlers ([exn:fail? (lambda (_) (channel-put result #f))])
                                (channel-put result (string-trim (port->string out)))))))
    (define v (sync/timeout version-timeout result))
    (unless v (subprocess-kill p #t))
    (kill-thread reader)
    (and v (car (string-split v "\n")))))

;; The first dotted version number in a version line: "9.0" from
;; "Welcome to Racket v9.0 [cs]", "3.13.16" from "Python 3.13.16",
;; "22.23.2" from "v22.23.2". #f when the line carries no number.
(define (extract-version line)
  (define m (and line (regexp-match #px"v?(\\d+\\.\\d+(?:\\.\\d+)?)" line)))
  (and m (second m)))

(define (detect-one runtime)
  (define prog (find-program (cdr (assoc runtime runtime-programs))))
  (define version (and prog (extract-version (version-line (list prog "--version")))))
  (and (non-empty-string? (or version "")) version))

;; Hash racket/python/node -> version string, or #f when absent here.
(define (detect-runtimes)
  (for/hasheq ([r (in-list runtime-order)])
    (values r (detect-one r))))

;; The reported version for a runtime, or #f when the node did not report
;; it at all (an older client) or reported it absent.
(define (runtime-version runtimes r)
  (define v (or (hash-ref runtimes r #f)
                (hash-ref runtimes (runtime->symbol r) #f)
                (hash-ref runtimes (if (symbol? r) (symbol->string r) r) #f)))
  (and (string? v) (non-empty-string? (string-trim v)) v))
