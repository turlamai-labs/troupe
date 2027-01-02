#lang racket/base

;; Regression: when the browser chat stream closes before a final frame,
;; the page must keep polling /api/history until the turn's final entry
;; (agent/error/aborted) lands, instead of ending the thread on the drop.
;;
;; The structural and fixture check lives in tests/stream-recovery.mjs and is
;; run with Node. The test is skipped when Node is not on PATH.

(module+ test
  (require rackunit
           racket/file
           racket/system
           racket/runtime-path
           racket/path)

  (define-runtime-path repo-root "..")
  (define script (simplify-path (build-path repo-root "tests" "stream-recovery.mjs")))
  (define node (find-executable-path "node"))

  (if node
      (let ([out (make-temporary-file "stream-recovery-check~a.out")])
        (define cmd (format "\"~a\" \"~a\" > \"~a\" 2>&1" node (path->string script) out))
        (define code (system/exit-code cmd))
        (define log (with-handlers ([exn:fail:filesystem? (lambda (_) "")])
                      (file->string out #:mode 'text)))
        (delete-file out)
        (check-equal? code 0 (format "stream recovery check failed: ~a" log)))
      (check-true #t "node not found; stream recovery test skipped")))
