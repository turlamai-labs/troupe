#lang racket/base

;; Stand-in for a headless engine: prints one JSON reply with a session
;; id, and says so when it was resumed.

(require json)

(define resumed (member "--resume" (vector->list (current-command-line-arguments))))
(displayln (jsexpr->string (hasheq 'sessionId "fake-session"
                                   'response (if resumed "resumed" "fresh"))))
;; FAKE_HANG_AFTER_REPLY: print the reply and never exit, the way an
;; engine that forgets to leave behaves after its last message.
(when (getenv "FAKE_HANG_AFTER_REPLY")
  (flush-output)
  (let loop () (sleep 60) (loop)))
