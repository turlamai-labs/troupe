#lang racket/base

;; Real-click regression for the conversation page and the agent row menu.
;; The browser driver runs under Node (tests/ui-click-test.mjs) over the CDP;
;; it serves public/ offline, launches headless Edge/Chrome and dispatches
;; real mouse events. The script itself skips when no browser is installed;
;; this wrapper skips when Node is not on PATH.

(module+ test
  (require rackunit
           racket/port
           racket/runtime-path)

  (define-runtime-path repo-root "..")
  (define script (simplify-path (build-path repo-root "tests" "ui-click-test.mjs")))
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
                      (string-append "UI click regression failed:\n"
                                      (get-output-string stderr) "\n" (get-output-string stdout))))
      (printf "node not available; skipping UI click regression\n")))
