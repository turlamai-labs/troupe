#lang racket/base

;; The node client against a loopback fake server that speaks the node
;; protocol: the register/poll handshake, one job running its turn with
;; chunk and done events, a question answered back through the answer
;; poll, a cancel flag reaching the local engine, 401 stopping the loop,
;; and a refused connection backing off then recovering when the server
;; comes up.

(require json
         rackunit
         racket/file
         racket/list
         racket/runtime-path
         racket/string
         racket/tcp
         "chat.rkt"
         "connectors.rkt"
         "history.rkt"
         "node.rkt"
         "runtime.rkt")

(define-runtime-path fake-agent "../engines/acp-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))

(define work (make-temporary-file "troupe-node-test-~a" 'directory))

;; The local machine probes its own runtimes; Racket runs the tests, so
;; it must be detected here.
(check-not-false (hash-ref (detect-runtimes) 'racket #f)
                  "Racket is detected on the test machine")

;; ---------- fake server ----------------------------------------------------------------------

(define (make-fake-server [port #f])
  (define state (make-hash))
  (define lock (make-semaphore 1))
  (define (state-get k)
    (call-with-semaphore lock (lambda () (hash-ref state k #f))))
  (define (state-set! k v)
    (call-with-semaphore lock (lambda () (hash-set! state k v))))
  (define cust (make-custodian))
  (define listener (tcp-listen (or port 0) 8 #t "127.0.0.1"))
  (define-values (_host actual-port _ip _zero) (tcp-addresses listener #t))

  (define (header-value headers name)
    (for/or ([h (in-list headers)])
      (and (string-ci=? (car h) name) (cdr h))))

  (define (header-line l)
    (define m (regexp-match #rx"^([^:]*):(.*)$" l))
    (and m (cons (string-trim (second m)) (string-trim (third m)))))

  (define (read-request in)
    (define line (read-line in 'any))
    (define parts (string-split line))
    (define method (car parts))
    (define path (cadr parts))
    (define headers
      (let loop ([hs '()])
        (define l (read-line in 'any))
        (if (or (eof-object? l) (string=? l ""))
            (reverse hs)
            (let ([h (header-line l)])
              (loop (if h (cons h hs) hs))))))
    (define clen (let ([v (header-value headers "content-length")])
                   (and v (string->number v))))
    (define body (if (and clen (> clen 0)) (read-bytes clen in) #""))
    (values method path headers body))

  (define (respond out status j extra)
    (define body (jsexpr->bytes j))
    (define text (case status [(200) "OK"] [(401) "Unauthorized"] [(404) "Not Found"] [else "Error"]))
    (define headers
      (append extra
              (list (cons "Content-Type" "application/json; charset=utf-8")
                    (cons "Content-Length" (number->string (bytes-length body))))))
    (fprintf out "HTTP/1.1 ~a ~a\r\n~a\r\n"
             status text
             (apply string-append
                    (for/list ([h (in-list headers)])
                      (format "~a: ~a\r\n" (car h) (cdr h)))))
    (write-bytes body out)
    (flush-output out))

  (define (route method path j in out)
    (cond
      [(equal? path "/api/account/login")
       (if (state-get 'reject-login)
           (respond out 401 (hasheq 'ok #f 'error "bad-credentials" 'message "wrong name or password") '())
           (respond out 200
                    (hasheq 'ok #t 'account (hasheq 'id "owner" 'name (hash-ref j 'name "")))
                    (list (cons "X-Troupe-Session" "test-token"))))]
      [(equal? path "/api/node/register")
       (if (state-get 'unauthorized)
           (respond out 401 (hasheq 'ok #f 'error "account-required") '())
           (begin
             (state-set! 'register j)
             (state-set! 'registers (cons j (or (state-get 'registers) '())))
             (respond out 200 (hasheq 'ok #t 'nodeId "n-test" 'interval 25) '())))]
      [(equal? path "/api/node/poll")
       (state-set! 'polls (cons j (or (state-get 'polls) '())))
       (cond
         [(state-get 'refuse-poll-once)
          (state-set! 'refuse-poll-once #f)
          (respond out 401 (hasheq 'ok #f 'error "session-expired") '())]
         [else
          (define job (state-get 'next-job))
          (state-set! 'next-job #f)
          (respond out 200 (hasheq 'ok #t 'job job) '())])]
      [(equal? path "/api/node/event")
       (state-set! 'events (cons (list (hash-ref j 'type) j) (or (state-get 'events) '())))
       (respond out 200 (hasheq 'ok #t) '())]
      [(equal? path "/api/node/answer")
       (let loop ()
         (define answer (state-get 'answer))
         (cond
           [answer (respond out 200 (hasheq 'ok #t 'optionId answer) '())]
           [(or (state-get 'refused) (state-get 'finished))
            (respond out 200 (hasheq 'ok #t 'optionId #f 'finished #t) '())]
           [else (sleep 0.05) (loop)]))]
      [(equal? path "/api/node/cancel")
       (respond out 200 (hasheq 'ok #t 'cancelled (state-get 'cancelled)) '())]
      [else
       (respond out 404 (hasheq 'ok #f 'error "no such route") '())]))

  (define (handle in out)
    (define-values (method path _headers body) (read-request in))
    (define j (and (> (bytes-length body) 0)
                   (with-handlers ([exn:fail? (lambda (_) #f)]) (bytes->jsexpr body))))
    (route method path j in out)
    (close-input-port in)
    (close-output-port out))

  (define accept-thread
    (parameterize ([current-custodian cust])
      (thread
       (lambda ()
         (let loop ()
           (with-handlers ([exn:fail? (lambda (_) (void))])
             (define-values (in out) (tcp-accept listener))
             (thread
              (lambda ()
                (with-handlers ([exn:fail? void]) (handle in out)))))
           (loop))))))

  (define (stop)
    (tcp-close listener)
    (custodian-shutdown-all cust)
    (with-handlers ([exn:fail? void]) (thread-wait accept-thread)))

  (list actual-port state stop))

(define (server-url port)
  (format "http://127.0.0.1:~a" port))

(define (wait-for pred [timeout 8.0])
  (define deadline (+ (current-inexact-milliseconds) (* timeout 1000.0)))
  (let loop ()
    (cond [(pred) #t]
          [(> (current-inexact-milliseconds) deadline) #f]
          [else (sleep 0.05) (loop)])))

(define (events state type)
  (for/list ([e (in-list (hash-ref state 'events '()))]
             #:when (equal? (car e) type))
    (cadr e)))

(define (make-job id conversation text)
  (hasheq 'jobId id 'conversation conversation 'engine "doubao"
          'text text 'instructions "" 'agentId #f))

(parameterize ([current-workspace work]
                [current-history-dir work]
                [current-connectors-file (build-path work "no-connectors.json")]
                [current-troupe-mcp #f]
                [current-node-cancel-interval 0.05]
                [current-node-answer-interval 0.05]
                [current-launcher
                 (lambda (id)
                   (if (equal? id "doubao")
                       (list racket-exe (path->string fake-agent))
                       #f))])

  ;; ---------- login -------------------------------------------------------------------------

  (define srv0 (make-fake-server))
  (define token (node-login! (server-url (first srv0)) "owner" "pass-123456"))
  (check-equal? token "test-token")
  (hash-set! (second srv0) 'reject-login #t)
  (check-exn exn:fail? (lambda () (node-login! (server-url (first srv0)) "owner" "wrong")))
  ((third srv0))

  ;; ---------- register/poll handshake and one job ------------------------------------------

  (define srv1 (make-fake-server))
  (define st1 (second srv1))
  (hash-set! st1 'next-job (make-job "j1" "nc1" "ping"))
  (hash-set! st1 'refused #t)
  (define statuses1 null)
  (define h1
    (start-node! #:server (server-url (first srv1)) #:token "test-token" #:name "test-node"
                 #:on-status (lambda (s d) (set! statuses1 (cons (list s d) statuses1)))))

  (check-true (wait-for (lambda () (pair? (events st1 "done")))) "the job reaches done")
  (define reg1 (hash-ref st1 'register))
  (check-equal? (hash-ref reg1 'name) "test-node")
  (check-not-false (member (hash-ref reg1 'platform) '("windows" "macos" "linux")))
  (define engines1 (hash-ref reg1 'engines))
  (check-true (list? engines1))
  (check-true (for/and ([e (in-list engines1)])
                (and (hash-ref e 'id #f)
                     (hash-ref e 'name #f)
                     (boolean? (hash-ref e 'installed #f)))))
  (define poll1 (car (hash-ref st1 'polls)))
  (check-equal? (hash-ref poll1 'nodeId) "n-test")
  (check-equal? (string-join (map (lambda (e) (hash-ref e 'text "")) (events st1 "chunk")) "") "pong")
  (define done1 (car (events st1 "done")))
  (check-equal? (hash-ref done1 'stopReason) "end_turn")
  (check-equal? (node-status h1) '(online ""))
  (check-not-false (member 'online (map car statuses1)))
  (check-not-false (member 'connecting (map car statuses1)))
  (node-stop! h1)
  ((third srv1))

  ;; ---------- a question from the engine reaches the server and the answer flows back -------

  (define srv2 (make-fake-server))
  (define st2 (second srv2))
  (hash-set! st2 'next-job (make-job "j2" "nc2" "run it"))
  (define h2
    (start-node! #:server (server-url (first srv2)) #:token "test-token" #:name "test-node"
                 #:on-status void))
  (check-true (wait-for (lambda () (pair? (events st2 "question"))))
              "the question reaches the server")
  (hash-set! st2 'answer "allow")
  (check-true (wait-for (lambda () (pair? (events st2 "done"))))
              "the answered turn reaches done")
  (define q2 (car (events st2 "question")))
  (check-equal? (hash-ref (hash-ref q2 'question) 'title) "run make")
  (define tool-completed?
    (for/or ([ev (in-list (history-load "nc2"))]
             #:when (equal? (hash-ref ev 'type "") "tool"))
      (equal? (hash-ref ev 'status "") "completed")))
  (check-true tool-completed? "the approved tool call completes")
  (node-stop! h2)
  ((third srv2))

  ;; ---------- the cancel flag asks the local engine to stop ----------------------------------

  (define srv3 (make-fake-server))
  (define st3 (second srv3))
  (hash-set! st3 'cancelled #t)
  (hash-set! st3 'refused #t)
  (hash-set! st3 'next-job (make-job "j3" "nc3" "ping"))
  (define cancels null)
  (define h3 #f)
  (parameterize ([current-node-cancel
                  (lambda (conv) (set! cancels (cons conv cancels)) (chat-cancel! conv))])
    (set! h3 (start-node! #:server (server-url (first srv3)) #:token "test-token" #:name "test-node"
                          #:on-status void)))
  (check-true (wait-for (lambda () (pair? cancels))) "the cancel reaches the local engine")
  (check-equal? (car cancels) "nc3")
  (node-stop! h3)
  ((third srv3))

  ;; ---------- a job's model and skills reach the turn options ------------------------------

  (define srv7 (make-fake-server))
  (define st7 (second srv7))
  (define captured-options #f)
  (hash-set! st7 'refused #t)
  (hash-set! st7 'next-job
             (hasheq 'jobId "j4" 'conversation "nc4" 'engine "doubao"
                     'text "ping" 'instructions "" 'agentId #f
                     'model "test-model"
                     'vault "D:/Notes"
                     'skills (list (hasheq 'name "greet" 'hash "h1"
                                       'files (list (hasheq 'path "SKILL.md"
                                                 'content "Greet skill body."))))))
  (parameterize ([current-node-run-turn
                  (lambda (eng conv text oc oq ot instr aid)
                    (set! captured-options (current-turn-options))
                    (chat-turn! eng conv text oc oq ot instr aid))])
    (define h7
      (start-node! #:server (server-url (first srv7)) #:token "test-token" #:name "test-node"
                   #:on-status void))
    (check-true (wait-for (lambda () (pair? (events st7 "done")))) "the injected job reaches done")
    (check-equal? (hash-ref captured-options 'model) "test-model")
    (check-equal? (hash-ref captured-options 'vault) "D:/Notes")
    (check-false (hash-ref captured-options 'secretsIni #f) "no secrets.ini configured")
    (define captured-skill (car (hash-ref captured-options 'skills)))
    (check-equal? (hash-ref captured-skill 'name) "greet")
    (check-equal? (hash-ref captured-skill 'hash) "h1")
    (check-equal? (hash-ref (car (hash-ref captured-skill 'files)) 'content) "Greet skill body.")
    ;; A poll after the job reports the cached skill hash so the hub can
    ;; skip files.
    (define (reported-hashes)
      (for/or ([p (in-list (hash-ref st7 'polls '()))])
        (hash-ref p 'skillHashes #f)))
    (check-true (wait-for reported-hashes) "the next poll reports the cached hash")
    (check-equal? (reported-hashes) (hasheq 'greet "h1"))
    ;; doubao has no skills directory, so the skill markdown is inlined in the rules.
    (check-regexp-match #rx"Greet skill body."
                        (hash-ref (car (history-load "nc4")) 'text))
    (node-stop! h7))
  ((third srv7))

  ;; ---------- a skill needing a runtime this node lacks refuses before the engine starts ----

  (define srv9 (make-fake-server))
  (define st9 (second srv9))
  (define turned? #f)
  (hash-set! st9 'next-job
             (hasheq 'jobId "j9" 'conversation "nc9" 'engine "doubao"
                     'text "run the cobol skill" 'instructions "" 'agentId #f
                     'skills (list (hasheq 'name "cobol-skill" 'content "Cobol body."
                                           'runtime (list "cobol")))))
  (parameterize ([current-node-runtimes (hasheq 'racket "9.0" 'python #f 'node #f)]
                 [current-node-run-turn
                  (lambda (eng conv text oc oq ot instr aid)
                    (set! turned? #t)
                    (chat-turn! eng conv text oc oq ot instr aid))])
    (define h9
      (start-node! #:server (server-url (first srv9)) #:token "test-token" #:name "test-node"
                   #:on-status void))
    (check-true (wait-for (lambda () (pair? (events st9 "error"))))
                 "the missing-runtime refusal reaches the server as an error")
    (check-false turned? "the engine never starts for a skill the node cannot run")
    (define refuse (car (events st9 "error")))
    (check-equal? (hash-ref refuse 'type) "error")
    (check-not-false (regexp-match #rx"节点「test-node」缺少 Cobol（技能 cobol-skill 需要它）"
                                    (hash-ref refuse 'message "")))
    ;; The job ends normally, not as a timeout: the node goes back to polling.
    (check-true (wait-for (lambda () (>= (length (hash-ref st9 'polls '())) 2)))
                 "the refused job frees the node to poll again")
    (node-stop! h9))
  ((third srv9))

  ;; ---------- a finished job aborts the stuck turn and the node polls again -----------------

  (define srv8 (make-fake-server))
  (define st8 (second srv8))
  (define cancels8 null)
  (hash-set! st8 'next-job (make-job "j8" "nc8" "hang"))
  ;; The hub has already finished the job (timeout or cancel); the cancel
  ;; poller reports finished, the same signal as a user cancel.
  (hash-set! st8 'cancelled #t)
  (hash-set! st8 'finished #t)
  (parameterize ([current-node-cancel
                  (lambda (conv)
                    (set! cancels8 (cons conv cancels8))
                    (chat-cancel! conv)
                    (chat-forget! conv))])
    (define h8
      (start-node! #:server (server-url (first srv8)) #:token "test-token" #:name "test-node"
                   #:on-status void))
    (check-true (wait-for (lambda () (pair? cancels8))) "the finished job aborts the local turn")
    (check-equal? (car cancels8) "nc8")
    ;; The stuck engine session is closed, not left holding the conversation.
    (check-true (wait-for (lambda () (not (chat-session-alive? "nc8"))))
                "the fake session is closed")
    ;; The node goes back to polling: a second poll arrives after the abort.
    (check-true (wait-for (lambda () (>= (length (hash-ref st8 'polls '())) 2)))
                "the node polls again after the abort")
    (node-stop! h8))
  ((third srv8))

  ;; ---------- 401 stops the loop ------------------------------------------------------------

  (define srv4 (make-fake-server))
  (define st4 (second srv4))
  (hash-set! st4 'unauthorized #t)
  (define h4
    (start-node! #:server (server-url (first srv4)) #:token "bad" #:name "test-node"
                 #:on-status void))
  (check-true (wait-for (lambda () (equal? (car (node-status h4)) 'unauthorized)))
              "a signed-out session reports unauthorized")
  (node-stop! h4)
  ((third srv4))

  ;; ---------- a server that forgot the node gets one more registration ----------------------

  (define srv6 (make-fake-server))
  (define st6 (second srv6))
  (define h6
    (start-node! #:server (server-url (first srv6)) #:token "test-token" #:name "test-node"
                 #:on-status void))
  (check-true (wait-for (lambda () (eq? (car (node-status h6)) 'online))) "online")
  (hash-set! st6 'refuse-poll-once #t)
  (check-true (wait-for (lambda ()
                          (and (>= (length (hash-ref st6 'registers '())) 2)
                               (eq? (car (node-status h6)) 'online))))
              "the node registers again and is online")
  (node-stop! h6)
  ((third srv6))

  ;; ---------- a refused connection backs off, then recovers when the server comes up ---------

  (define probe (tcp-listen 0 4 #t "127.0.0.1"))
  (define-values (_hp refused-port _ip _zero) (tcp-addresses probe #t))
  (tcp-close probe)
  (define h5
    (start-node! #:server (server-url refused-port) #:token "test-token" #:name "test-node"
                 #:on-status void))
  (check-true (wait-for (lambda () (eq? (car (node-status h5)) 'backoff)))
              "a refused connection backs off")
  (define srv5 (make-fake-server refused-port))
  (check-true (wait-for (lambda () (equal? (car (node-status h5)) 'online)) 10)
              "the node reconnects once the server is up")
  (node-stop! h5)
  ((third srv5)))

(delete-directory/files work)
