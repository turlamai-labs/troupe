#lang racket/base

;; Stand-in for a headless engine: prints one JSON reply with a session
;; id, and says so when it was resumed.

(require json)

(define resumed (member "--resume" (vector->list (current-command-line-arguments))))
(displayln (jsexpr->string (hasheq 'sessionId "fake-session"
                                   'response (if resumed "resumed" "fresh"))))
