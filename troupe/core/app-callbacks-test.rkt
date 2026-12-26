#lang racket/base

;; What a running app may ask of Troupe: the agents it can address,
;; its own conversations (and never another app's), one question
;; answered by an agent, and telling the person no more than the cap.

(require rackunit
         json
         racket/file
         "app-callbacks.rkt"
         "history.rkt"
         "app-server.rkt")

(define root (make-temporary-directory "troupe-cb-~a"))
(define asked '())

(define api
  (make-agent-api (lambda (agent conversation prompt)
                   (set! asked (cons (list agent conversation prompt) asked))
                   (history-append! conversation (hash 'type "user" 'text prompt 'engine "zcode"))
                   (history-append! conversation (hash 'type "agent" 'text (format "~a answers: ~a" agent prompt) 'stopReason "end_turn")))
                 (lambda () (list (hash 'id "a1" 'name "Ada" 'description "numbers")
                                  (hash 'id "a2" 'name "Bob" 'description "")))))

(define (call method path [value (hash)])
  (with-handlers ([exn:fail:app-callback? (lambda (e) (list 'error (exn:fail:app-callback-status e) (exn-message e)))])
    (api "app1" method path value)))

(parameterize ([current-history-dir root])
  (test-case "the agents an app may address"
    (check-equal? (map (lambda (a) (hash-ref a 'id)) (call "GET" "agents")) '("a1" "a2")))

  (test-case "a question gets a conversation of the app's own, with the answer"
    (define r (call "POST" "ask" (hash 'prompt "what is 2+2")))
    (define c (hash-ref r 'conversation))
    (check-true (app-conversation? "app1" c))
    (check-equal? (hash-ref r 'text) "a1 answers: what is 2+2")
    (check-equal? (map car asked) '("a1"))
    (define again (call "POST" "ask" (hash 'prompt "and 3+3" 'conversation c 'agent "a2")))
    (check-equal? (hash-ref again 'conversation) c)
    (check-equal? (map (lambda (m) (hash-ref m 'role)) (hash-ref (call "GET" (string-append "conversations/" c)) 'messages))
                  '("user" "assistant" "user" "assistant")))

  (test-case "the app sees its own conversations and no other app's"
    (define other (app-conversation-prefix "app2"))
    (history-append! (string-append other "x") (hash 'type "user" 'text "theirs" 'engine "zcode"))
    (check-equal? (length (call "GET" "conversations")) 1)
    (check-equal? (call "GET" "nope") (list 'error 404 "no such route"))
    (define not-mine (string-append other "x"))
    (check-equal? (call "GET" (string-append "conversations/" not-mine)) (list 'error 404 "no such conversation")))

  (test-case "a bad ask is refused before any agent runs"
    (check-equal? (call "POST" "ask" (hash)) (list 'error 400 "prompt is required"))
    (check-equal? (call "POST" "ask" (hash 'prompt "x" 'conversation "someone-elses")) (list 'error 400 "conversation is not this app's"))
    (check-equal? (length asked) 2))

  (test-case "deleting a conversation of the app"
    (define c (hash-ref (call "POST" "ask" (hash 'prompt "bye")) 'conversation))
    (check-equal? (hash-ref (call "DELETE" (string-append "conversations/" c)) 'deleted) #t)
    (check-equal? (length (call "GET" "conversations")) 1))

  (test-case "an app may tell the person no more than the cap in an hour"
    (define shown '())
    (define notify! (make-app-notify! (lambda (title body quiet) (set! shown (cons (list title body quiet) shown)))))
    (for ([i (in-range notify-hourly-cap)]) (hash-ref (notify! "app1" "POST" (hash 'title (format "t~a" i))) 'shown))
    (check-equal? (length shown) notify-hourly-cap)
    (check-equal? (hash-ref (notify! "app1" "POST" (hash 'title "over")) 'shown) #f)
    (check-equal? (hash-ref (notify-status "app1") 'remaining) 0)
    (check-true (hash-ref (notify-status "app2") 'allowed))
    (check-exn exn:fail:app-callback? (lambda () (notify! "app1" "POST" (hash 'title (make-string 200 #\x)))))
    (check-equal? (length shown) notify-hourly-cap))

  (test-case "a quiet notification passes the flag on for the shell to decide"
    (define seen #f)
    (define notify! (make-app-notify! (lambda (t b q) (set! seen q))))
    (notify! "app9" "POST" (hash 'title "x" 'body "y" 'quiet #t))
    (check-equal? seen #t)))
