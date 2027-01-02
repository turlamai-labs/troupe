#lang racket/base

;; Regression contract for the agent-reply markdown renderer (public/md.js).
;; The renderer runs under Node; this test shells out to the Node assertion
;; script and skips gracefully when Node is not installed.
(module+ test
  (require rackunit
           racket/port
           racket/runtime-path)

  (define-runtime-path repo-root "..")
  (define script (simplify-path (build-path repo-root "tests" "md-render-test.mjs")))
  (define node (find-executable-path "node"))

  (if node
      (let-values ([(p out in err) (subprocess #f #f #f (path->string node) (path->string script))])
        (close-output-port in)
        (define stdout (open-output-bytes))
        (define stderr (open-output-bytes))
        (define reader (thread (lambda () (copy-port out stdout))))
        (define drain (thread (lambda () (copy-port err stderr))))
        (subprocess-wait p)
        (thread-wait reader)
        (thread-wait drain)
        (close-input-port out)
        (close-input-port err)
        (check-equal? (subprocess-status p) 0
                      (string-append "markdown renderer regression failed:\n"
                                      (get-output-string stderr) "\n" (get-output-string stdout))))
      (printf "node not available; skipping markdown renderer regression\n")))
