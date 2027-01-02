#lang racket/base

;; The desktop side of the node protocol (see NODE-PROTOCOL.md): this
;; client registers this machine with the Troupe server, long-polls for
;; jobs, runs each turn over the local engine through chat.rkt, and
;; streams chunks, tool calls, questions, done and error events back.
;; A side thread watches each running turn for a cancel flag. Network
;; and server failures are waited out with exponential backoff; a 401
;; stops the loop because the session was signed out.

(require json
         net/url
         openssl
         racket/async-channel
         racket/file
         racket/format
         racket/list
         racket/port
         racket/string
         racket/tcp
         "../engines/status.rkt"
         "../engines/default-model.rkt"
         "chat.rkt"
         "runtime.rkt"
         racket/path)

(provide node-login!
         start-node!
         node-status
         node-stop!
         ;; Test seams: the poll cadences, the cancel hook, the turn
         ;; call and the reported runtimes a test can override without
         ;; touching chat.rkt or probing the machine.
         current-node-cancel-interval
         current-node-answer-interval
         current-node-cancel
         current-node-run-turn
         current-node-runtimes)

;; ---------- tunables ------------------------------------------------------------------------

;; The poll request outlives the server's 25 s hold, so it never times
;; out before the server answers.
(define poll-timeout 40)
(define register-timeout 15)
(define event-timeout 15)
(define answer-timeout 40)
(define cancel-timeout 10)

;; Backoff: 2 s, doubling, capped at 30 s.
(define backoff-start 2)
(define backoff-cap 30)

;; How often the cancel flag is polled during a turn.
(define current-node-cancel-interval (make-parameter 2.0))
;; How often the answer poll retries while the owner has not answered.
(define current-node-answer-interval (make-parameter 1.0))
;; Stops the local engine for a conversation and drops its session: the
;; ACP session is shut down (process tree killed) or the headless process
;; killed, so the blocked turn returns within a few seconds. The hook is
;; over this so a test can observe the cancel without replacing the launcher.
(define (node-abort! conversation)
  (chat-cancel! conversation)
  (chat-forget! conversation))

(define current-node-cancel (make-parameter node-abort!))

;; Hook over chat-turn! so a test can observe the turn options a job
;; carried without replacing the engine launcher.
(define current-node-run-turn (make-parameter chat-turn!))

;; The runtimes this machine reports: a hash racket/python/node -> version
;; or #f. #f makes the node probe the local machine once; a test injects a
;; fixed hash to exercise the missing-runtime refusal without it.
(define current-node-runtimes (make-parameter #f))

;; The runtimes the job's skills need but this node lacks: an alist of
;; runtime -> skill names. Empty when every required runtime is present.
(define (missing-runtimes skills runtimes)
  (for/fold ([missing (hash)])
            ([s (in-list skills)])
    (define skill-name (hash-ref s 'name ""))
    (for/fold ([acc missing])
              ([r (in-list (or (hash-ref s 'runtime '()) '()))])
      (if (runtime-version runtimes r)
          acc
          (hash-update acc r (lambda (names) (append names (list skill-name))) '())))))

;; 「节点「<name>」缺少 Racket、Python（技能 a、b 需要它们）；在这台电脑上
;; 安装后重试，或换一个节点」. A single missing runtime and skill uses
;; the singular 它.
(define (missing-runtime-message node-name missing)
  (define known '(racket python node))
  (define ordered
    (append (filter-map (lambda (r) (and (hash-ref missing r #f) r)) known)
            (remove* known (hash-keys missing))))
  (define labels (map runtime-label ordered))
  (define skills (remove-duplicates (append-map (lambda (names) (or names '()))
                                                 (hash-values missing))))
  (define pronoun (if (> (+ (length ordered) (length skills)) 2) "它们" "它"))
  (format "节点「~a」缺少 ~a（技能 ~a 需要~a）；在这台电脑上安装后重试，或换一个节点"
          node-name (string-join labels "、") (string-join skills "、") pronoun))
;; The node's state directory: TROUPE_ROOT when set, else the platform
;; preferences folder, the same place client.json lives.
(define (node-state-dir)
  (define env (getenv "TROUPE_ROOT"))
  (if (and env (non-empty-string? (string-trim env)))
      (string-trim env)
      (build-path (find-system-path 'pref-dir) "Troupe")))

;; Resolves the secrets.ini path the unpacked skills reference: the
;; TROUPE_SECRETS_INI environment var first, then a secrets.ini next to
;; client.json. #f when neither exists; the placeholder is then left in
;; place. Secret contents never travel in a job.
(define (resolve-secrets-ini)
  (define env (getenv "TROUPE_SECRETS_INI"))
  (cond [(and env (non-empty-string? (string-trim env))) (string-trim env)]
        [else
         (define beside (build-path (node-state-dir) "secrets.ini"))
         (and (file-exists? beside) (path->string beside))]))

;; ---------- platform ------------------------------------------------------------------------

(define (platform-name)
  (case (system-type 'os)
    [(windows) "windows"]
    [(macos macosx) "macos"]
    [else "linux"]))

;; Title-case form the HTTP UA and the session device name use.
(define (platform-title)
  (case (system-type 'os)
    [(windows) "Windows"]
    [(macos macosx) "macOS"]
    [else "Linux"]))

;; ---------- HTTP ----------------------------------------------------------------------------

(define (split-server server)
  (define u (string->url server))
  (define scheme (or (url-scheme u) "http"))
  (define host (url-host u))
  (unless host (raise-argument-error 'node "http://host[:port][/prefix] url" server))
  (define port (or (url-port u) (if (equal? scheme "https") 443 80)))
  (define base (string-join (map path/param-path (url-path u)) "/"))
  (values scheme host port base))

(define (join-path base route)
  (define parts (append (filter non-empty-string? (string-split base "/"))
                        (filter non-empty-string? (string-split route "/"))))
  (string-append "/" (string-join parts "/")))

(define (header-lookup headers name)
  (for/or ([h (in-list headers)])
    (and (string-ci=? (car h) name) (cdr h))))

(define (read-bytes* in n)
  (or (read-bytes n in) #""))

(define (read-http-body in headers)
  (define clen (let ([v (header-lookup headers "content-length")])
                  (and v (string->number v))))
  (define chunked? (let ([v (header-lookup headers "transfer-encoding")])
                     (and v (regexp-match? #px"chunked" v))))
  (cond
    [chunked?
     (with-output-to-bytes
      (lambda ()
        (let loop ()
          (define l (read-line in 'any))
          (define n (and (string? l) (string->number (car (string-split l ";")) 16)))
          (when (and n (> n 0))
            (write-bytes (read-bytes* in n))
            (read-line in 'any)
            (loop)))))]
    [clen (read-bytes* in clen)]
    [else (or (port->bytes in) #"")]))

(define (header-line l)
  (define m (regexp-match #rx"^([^:]*):(.*)$" l))
  (and m (cons (string-trim (second m)) (string-trim (third m)))))

(define (read-http-headers in)
  (let loop ([hs '()])
    (define l (read-line in 'any))
    (cond
      [(or (eof-object? l) (string=? (string-trim l) "")) (reverse hs)]
      [else
       (define h (header-line l))
       (loop (if h (cons h hs) hs))])))

;; One JSON POST. Answers (list status headers jsexpr-or-#f); status 0
;; means the connection or the read failed outright.
(define (post-json server token route payload timeout)
  (define-values (scheme host port base-path) (split-server server))
  (define path (join-path base-path route))
  (define body (jsexpr->bytes payload))
  (define base-headers
    (list (cons "Content-Type" "application/json; charset=utf-8")
          (cons "User-Agent" (string-append "troupe-node/" (platform-title)))
          (cons "Connection" "close")))
  (define headers
    (if (non-empty-string? token)
        (cons (cons "X-Troupe-Session" token) base-headers)
        base-headers))
  (define cust (make-custodian))
  (define result
    (with-handlers ([exn:fail? (lambda (_) (list 0 '() #f))])
      (parameterize ([current-custodian cust])
        (thread (lambda () (sleep timeout) (custodian-shutdown-all cust)))
        (define-values (in out)
          (if (equal? scheme "https") (ssl-connect host port) (tcp-connect host port)))
        (define host-header
          (if (member port (list 80 443)) host (format "~a:~a" host port)))
        (fprintf out "POST ~a HTTP/1.1\r\nHost: ~a\r\nContent-Length: ~a\r\n~a\r\n"
                 path host-header (bytes-length body)
                 (apply string-append
                        (for/list ([h (in-list headers)])
                          (format "~a: ~a\r\n" (car h) (cdr h)))))
        (write-bytes body out)
        (flush-output out)
        (define status-line (read-line in 'any))
        (unless (string? status-line) (error 'post-json "no response"))
        (define status (string->number (second (string-split status-line))))
        (define hs (read-http-headers in))
        (define resp-body (read-http-body in hs))
        (close-input-port in)
        (close-output-port out)
        (define j
          (and (not (zero? (bytes-length resp-body)))
               (with-handlers ([exn:fail? (lambda (_) #f)])
                 (bytes->jsexpr resp-body))))
        (list status hs j))))
  (custodian-shutdown-all cust)
  result)

;; Classifies a response: 'ok with the parsed body, 'unauthorized,
;; 'gone (404), 'network, or 'error with the HTTP status.
(define (classify res)
  (define status (first res))
  (cond
    [(= status 0) 'network]
    [(= status 401) 'unauthorized]
    [(= status 404) 'gone]
    [(= status 200) (list 'ok (third res))]
    [else (list 'error status)]))

(define (failure-text res)
  (define status (first res))
  (if (= status 0) "connection refused" (format "HTTP ~a" status)))

(define (cookie-value headers name)
  (for/or ([h (in-list headers)])
    (and (string-ci=? (car h) "set-cookie")
         (for/or ([part (in-list (string-split (cdr h) ";"))])
           (define kv (string-split (string-trim part) "="))
           (and (>= (length kv) 2)
                (string=? (car kv) name)
                (string-join (cdr kv) "="))))))

;; ---------- login ---------------------------------------------------------------------------

;; Signs in with name and password and returns the session token. The
;; token comes from the X-Troupe-Session response header, falling back to
;; the troupe_session cookie. Raises on 401 or any non-200 answer.
(define (node-login! server name password)
  (define res (post-json server #f "/api/account/login"
                         (hasheq 'name name 'password password)
                         register-timeout))
  (define status (first res))
  (define headers (second res))
  (cond
    [(= status 401)
     (raise (exn:fail "login rejected (401): wrong name or password"
                       (current-continuation-marks)))]
    [(not (= status 200))
     (raise (exn:fail (format "login failed (~a)" (failure-text res))
                       (current-continuation-marks)))]
    [else
     (define token (or (header-lookup headers "x-troupe-session")
                       (cookie-value headers "troupe_session")))
     (unless (and token (non-empty-string? (string-trim token)))
       (raise (exn:fail "login response carried no session token"
                         (current-continuation-marks))))
     (string-trim token)]))

;; ---------- node handle ----------------------------------------------------------------------

(struct node-handle (thread custodian status-box stop-ch on-status node-id on-register) #:mutable)

;; Engines as the server lists them: local id, display name, and
;; installed as a plain boolean.
(define (engines-payload)
  (for/list ([e (in-list (engine-statuses))])
    (hasheq 'id (hash-ref e 'id "")
            'name (hash-ref e 'name "")
            'installed (and (hash-ref e 'installed #f) #t))))

;; Runtimes as the server stores them: racket/python/node -> version
;; string or #f when absent on this machine.
(define (runtimes-payload runtimes)
  (for/hasheq ([r (in-list runtime-order)])
    (values r (runtime-version runtimes r))))

(define (run-node handle server token name)
  (define stop-ch (node-handle-stop-ch handle))
  (define stopped? #f)
  (define (check-stop!)
    (set! stopped? (or stopped? (async-channel-try-get stop-ch)))
    stopped?)
  (define (sleep-stop sec)
    (sync/timeout sec stop-ch)
    (void))
  (define (report-state state detail)
    (set-box! (node-handle-status-box handle) (cons state detail))
    ((node-handle-on-status handle) state detail))
  ;; The job the node is currently running, reported back on the next poll
  ;; so the hub can tell a stale finished job apart from a fresh dispatch.
  (define held-job (box #f))
  ;; Runtimes reported to the hub and checked against the job's skills.
  (define runtimes (or (current-node-runtimes) (detect-runtimes)))
  ;; Skill names the node holds a cached copy of, mapped to the hash that
  ;; cache carries. Reported on poll so the hub omits unchanged skill files.
  (define known-skills (make-hash))

  ;; One event of a running turn. Failures are best effort: a dropped
  ;; connection must not take the loop down with it. If the hub already
  ;; finished the job (timeout or cancel) it answers `job-cancelled`:
  ;; stop the local engine right away instead of streaming into a dead job.
  (define (event! node-id jobId conversation type fields)
    (define type-name (if (string? type) type (symbol->string type)))
    (define payload
      (for/fold ([base (hasheq 'nodeId node-id 'jobId jobId 'type type-name)])
                ([(k v) (in-hash fields)])
        (hash-set base k v)))
    (define res (post-json server token "/api/node/event" payload event-timeout))
    (define kind (classify res))
    (when (and (pair? kind) (eq? (car kind) 'ok))
      (when (equal? (hash-ref (cadr kind) 'code "") "job-cancelled")
        ((current-node-cancel) conversation)))
    (void))

  ;; Long-polls for the owner's answer to the engine's question.
  ;; Returns the chosen option id, or #f when the job finished unanswered;
  ;; a null optionId without finished means keep waiting.
  ;; Every file under the conversation's apps/ directory: {path, content}
  ;; Files the turn wrote inside the conversation's directory, sent back
  ;; so the hub holds what a local engine would have produced. Text files
  ;; up to 4 MB; the injected skills and memory, dot entries and binaries
  ;; stay on the node.
  (define (built-app-files conversation)
    (define base (build-path (current-workspace) conversation))
    (if (directory-exists? base)
        (for/list ([f (in-list (find-files file-exists? base))]
                   #:when (and (<= (file-size f) 4000000)
                               (not (for/or ([part (in-list (explode-path (find-relative-path base f)))])
                                      (or (equal? part 'up)
                                          (regexp-match? #rx"^\\." (path->string part)))))
                               (not (regexp-match? #rx"\\.(png|jpg|jpeg|gif|webp|zip|woff2?|ttf|exe|pdf)$" (path->string f)))
                               (utf8-text? f)))
          (hasheq 'path (string-replace (path->string (find-relative-path base f)) "\\" "/")
                  'content (file->string f)))
        '()))
  (define (utf8-text? f)
    (with-handlers ([exn:fail? (lambda (_) #f)])
      (file->string f)
      #t))

(define (wait-answer node-id jobId)
    (let loop ()
      (define res (post-json server token "/api/node/answer"
                             (hasheq 'nodeId node-id 'jobId jobId)
                             answer-timeout))
      (define kind (classify res))
      (cond
        [(and (pair? kind) (eq? (car kind) 'ok))
         (define j (cadr kind))
         (cond
           [(hash-ref j 'finished #f) #f]
           [(hash-ref j 'optionId #f) => (lambda (v) (and (non-empty-string? v) v))]
           ;; No answer yet: finished is #f and optionId is null, keep
           ;; polling instead of treating it as a refusal.
           [else (sleep-stop (current-node-answer-interval)) (loop)])]
        [(eq? kind 'unauthorized)
         (raise (exn:fail "session signed out while waiting for an answer"
                          (current-continuation-marks)))]
        [else
         (sleep-stop (current-node-answer-interval))
         (loop)])))

  ;; Polls the cancel flag for one turn and asks the local engine to
  ;; stop when the server says so.
  (define (cancel-poller node-id jobId conversation stop-ch)
    (let loop ()
      (unless (async-channel-try-get stop-ch)
        (sync/timeout (current-node-cancel-interval) stop-ch)
        (unless (async-channel-try-get stop-ch)
          (define res (post-json server token "/api/node/cancel"
                                 (hasheq 'nodeId node-id 'jobId jobId)
                                 cancel-timeout))
          (define kind (classify res))
          (when (and (pair? kind) (eq? (car kind) 'ok))
            (define j (cadr kind))
            (when (or (hash-ref j 'cancelled #f) (hash-ref j 'finished #f))
              ((current-node-cancel) conversation)))
          (loop)))))

  ;; Runs one job over the local engine. Any failure becomes an error
  ;; event; it never escapes to kill the poll loop.
  (define (run-job node-id job)
    (define jobId (hash-ref job 'jobId #f))
    (define conversation (hash-ref job 'conversation #f))
    (define engine (hash-ref job 'engine #f))
    (define text (hash-ref job 'text ""))
    (define instructions (hash-ref job 'instructions ""))
    (define agent-id (hash-ref job 'agentId #f))
    ;; Per-job model and task skills the hub attached to the job. Older
    ;; hubs send neither; the defaults leave the engine to its own
    ;; model and write no task skills. `vault` is the workspace notes
    ;; directory; `secretsIni` is resolved here on the node, never sent
    ;; by the hub.
    (define job-model (hash-ref job 'model ""))
    (define job-skills (hash-ref job 'skills '()))
    (define job-vault (or (hash-ref job 'vault "") ""))
    (define job-secrets (resolve-secrets-ini))
    ;; Record what this node now holds a cached copy of, so the next poll
    ;; lets the hub skip files for an unchanged skill. An entry the hub
    ;; sent without files was already cached from an earlier turn; its
    ;; previous hash stands.
    (for ([s (in-list job-skills)])
      (define nm (and (hash? s) (hash-ref s 'name #f)))
      (define h (and (hash? s) (hash-ref s 'hash #f)))
      (when (and nm h (hash-ref s 'files #f)) (hash-set! known-skills nm h)))
    (set-box! held-job jobId)
    (define cancel-stop (make-async-channel))
    (define poller (thread (lambda () (cancel-poller node-id jobId conversation cancel-stop))))
    (define (finish-poller) (async-channel-put cancel-stop #t))
    (define (clear-held) (set-box! held-job #f))
    ;; A skill this node cannot run (a missing Racket/Python/Node) refuses
    ;; the turn before the engine starts: an error event ends the job the
    ;; normal way, the hub records it as an error entry and retry works.
    (define missing (missing-runtimes job-skills runtimes))
    (if (pair? (hash-keys missing))
        (begin
          (event! node-id jobId conversation 'error
                  (hasheq 'message (missing-runtime-message name missing)))
          (finish-poller)
          (clear-held))
        (with-handlers ([exn:fail? (lambda (err)
                                     (event! node-id jobId conversation 'error
                                             (hasheq 'message (exn-message err)))
                                     (finish-poller)
                                     (clear-held))])
          (define (on-chunk piece)
            (event! node-id jobId conversation 'chunk (hasheq 'text piece)))
          (define (on-tool u)
            (event! node-id jobId conversation 'tool (hasheq 'tool u)))
          (define (on-question q)
            (event! node-id jobId conversation 'question (hasheq 'question q))
            (define option-id (wait-answer node-id jobId))
            (chat-answer! conversation option-id)
            option-id)
          (define result
            (parameterize ([current-turn-options
                            (hasheq 'strict (hash-ref job 'strict #f) 'model job-model 'skills job-skills
                                    'vault job-vault 'secretsIni job-secrets)])
              ((current-node-run-turn) engine conversation text on-chunk on-question
                                       on-tool instructions agent-id)))
          ;; An application built on this node lives here only; its files
          ;; go back with the turn so the hub can serve them.
          (define built (built-app-files conversation))
          (unless (null? built)
            (event! node-id jobId conversation 'files (hasheq 'files built)))
          (event! node-id jobId conversation 'done
                  (hasheq 'stopReason (hash-ref result 'stopReason "")))
          (finish-poller)
          (clear-held))))

  ;; `re-registered?` is set right after a registration made from a
  ;; refused poll: a second refusal then means the session itself is
  ;; gone (or another copy of this desktop holds the node), and the
  ;; loop stops instead of taking the node back and forth.
  (define (poll-loop node-id backoff [re-registered? #f])
    (unless (check-stop!)
      (define payload (make-hasheq))
      (hash-set! payload 'nodeId node-id)
      (hash-set! payload 'engines (engines-payload))
      (hash-set! payload 'models (default-models-payload))
      (when (unbox held-job) (hash-set! payload 'jobId (unbox held-job)))
      (when (> (hash-count known-skills) 0)
        (hash-set! payload 'skillHashes
                   (for/hash ([(nm h) (in-hash known-skills)])
                     (values (string->symbol nm) h))))
      (define res (post-json server token "/api/node/poll" payload poll-timeout))
      (define kind (classify res))
      (cond
        [(eq? kind 'unauthorized)
         (if re-registered?
             (report-state 'unauthorized "the session was signed out; sign in again")
             ;; The server lost the node's session (it restarted): the
             ;; registration is repeated with this session.
             (register-loop backoff-start #t))]
        [(eq? kind 'gone)
         ;; The server no longer knows this node: register again.
         (register-loop backoff)]
        [(and (pair? kind) (eq? (car kind) 'ok))
         (define j (cadr kind))
         (report-state 'online "")
         ;; The held job finished on the hub before the node let go of it:
         ;; the local turn was aborted, drop it and keep polling.
         (if (equal? (hash-ref j 'code "") "job-cancelled")
             (begin (set-box! held-job #f) (poll-loop node-id backoff-start))
             (let ([job (hash-ref j 'job #f)])
               (when job (run-job node-id job))
               (poll-loop node-id backoff-start)))]
        [else
         (report-state 'backoff
                        (format "poll failed (~a); retrying in ~a s" (failure-text res) backoff))
         (sleep-stop backoff)
         (poll-loop node-id (min backoff-cap (* 2 backoff)))])))

  (define (register-loop backoff [after-refusal? #f])
    (unless (check-stop!)
      (report-state 'connecting "registering with the server")
      (define hint (node-handle-node-id handle))
      (define base-payload
        (hasheq 'name name
                'platform (platform-name)
                'engines (engines-payload)
                'runtimes (runtimes-payload runtimes)
                'models (default-models-payload)))
      (define payload
        (if (non-empty-string? (or hint ""))
            (hash-set base-payload 'nodeId hint)
            base-payload))
      (define res (post-json server token "/api/node/register"
                            payload
                            register-timeout))
      (define kind (classify res))
      (cond
        [(eq? kind 'unauthorized)
         (report-state 'unauthorized "the session was signed out; sign in again")]
        [(and (pair? kind) (eq? (car kind) 'ok))
         (define node-id (hash-ref (cadr kind) 'nodeId #f))
         (if node-id
             (begin
               (set-node-handle-node-id! handle node-id)
               (let ([cb (node-handle-on-register handle)])
                 (when cb (cb node-id)))
               (poll-loop node-id backoff-start after-refusal?))
             (begin
               (report-state 'backoff "register answered without a node id")
               (sleep-stop backoff)
               (register-loop (min backoff-cap (* 2 backoff)))))]
        [else
         (report-state 'backoff
                       (format "registration failed (~a); retrying in ~a s"
                               (failure-text res) backoff))
         (sleep-stop backoff)
         (register-loop (min backoff-cap (* 2 backoff)))])))

  (register-loop backoff-start))

;; Starts the node loop in its own thread. The handle reads back the
;; latest status and stops the loop on demand.
(define (start-node! #:server server #:token token #:name name #:on-status on-status
                     #:node-id [hint #f] #:on-register [on-register #f])
  (unless (string? server) (raise-argument-error 'start-node! "server string" server))
  (unless (string? token) (raise-argument-error 'start-node! "token string" token))
  (unless (string? name) (raise-argument-error 'start-node! "name string" name))
  (unless (procedure? on-status) (raise-argument-error 'start-node! "status procedure" on-status))
  (when hint (unless (string? hint) (raise-argument-error 'start-node! "node-id string or #f" hint)))
  (when on-register (unless (procedure? on-register)
                      (raise-argument-error 'start-node! "on-register procedure" on-register)))
  (define cust (make-custodian))
  (define handle (node-handle #f cust (box (cons 'connecting "")) (make-async-channel)
                              on-status hint on-register))
  (define th
    (parameterize ([current-custodian cust])
      (thread (lambda () (run-node handle server token name)))))
  (set-node-handle-thread! handle th)
  handle)

;; The latest status as (list state detail-string); state is one of
;; 'connecting, 'online, 'backoff, 'unauthorized.
(define (node-status handle)
  (define v (unbox (node-handle-status-box handle)))
  (list (car v) (cdr v)))

;; Stops the loop and every thread it owns, then waits for its thread.
(define (node-stop! handle)
  (async-channel-put (node-handle-stop-ch handle) #t)
  (custodian-shutdown-all (node-handle-custodian handle))
  (thread-wait (node-handle-thread handle)))
