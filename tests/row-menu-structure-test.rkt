#lang racket/base

;; Regression: the sidebar agent and conversation rows must not nest a
;; <button> inside a <button>; the trailing ".more" control must be a real
;; <button> with its click listener attached to that button (the element the
;; DOM actually contains), not to a detached or wrapped node.
;;
;; The structural check lives in tests/row-menu-structure.mjs and is run with
;; Node. The test is skipped when Node is not on PATH.

(module+ test
  (require rackunit
           racket/file
           racket/system
           racket/runtime-path
           racket/path)

  (define-runtime-path repo-root "..")
  (define script (simplify-path (build-path repo-root "tests" "row-menu-structure.mjs")))
  (define node (find-executable-path "node"))

  (if node
      (let ([out (make-temporary-file "row-menu-check~a.out")])
        (define cmd (format "\"~a\" \"~a\" > \"~a\" 2>&1" node (path->string script) out))
        (define code (system/exit-code cmd))
        (define log (with-handlers ([exn:fail:filesystem? (lambda (_) "")])
                      (file->string out #:mode 'text)))
        (delete-file out)
        (check-equal? code 0 (format "row-menu structure check failed: ~a" log)))
      (check-true #t "node not found; row-menu structure test skipped")))
