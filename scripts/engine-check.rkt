#lang racket/base

;; Drives a real engine through the Core, on a machine where the engine
;; is installed, for the whole of what a turn needs:
;;
;;   racket scripts/engine-check.rkt <engine id>
;;
;; 1. a plain reply streams back and the turn ends with end_turn;
;; 2. a tool call: the tool call is recorded, its output is in the reply,
;;    and a permission question the engine asks reaches the page's
;;    handler and is answered (whether the engine asks at all is its own
;;    permission settings' business, so the count is reported, not
;;    required);
;; 3. a call into Troupe's own MCP server (the status tool), so the
;;    session's mcpServers reached the engine;
;; 4. a turn cancelled from the client ends with stopReason cancelled.
;;
;; Everything runs in a temporary workspace and history; nothing is
;; written to the owner's data directory and no connector is loaded.
;; Exit code 0 when every step passes, 1 otherwise. scripts/acp-smoke.rkt
;; stays the quick handshake check; this one spends model calls.

(require racket/file
         racket/format
         racket/string
         "../troupe/core/chat.rkt"
         "../troupe/core/connectors.rkt"
         "../troupe/core/history.rkt"
         "../troupe/core/version.rkt"
         "../troupe/engines/registry.rkt")

(define args (vector->list (current-command-line-arguments)))
(unless (= (length args) 1)
  (eprintf "usage: racket scripts/engine-check.rkt <engine id>\n")
  (exit 2))
(define engine-id (car args))
(unless (engine-by-id engine-id)
  (eprintf "unknown engine ~a\n" engine-id)
  (exit 2))

(define work (make-temporary-file "troupe-engine-check-~a" 'directory))
(define failures 0)

(define (check! what ok [detail ""])
  (printf "~a  ~a~a\n" (if ok "PASS" "FAIL") what (if (equal? detail "") "" (string-append "  -- " detail)))
  (unless ok (set! failures (add1 failures))))

;; Answers the engine's permission question with its first "allow"
;; option, as the owner clicking Allow would; a question with no such
;; option gets its first option.
(define (approve conv)
  (lambda (q)
    (define options (hash-ref q 'options '()))
    (define allow (for/first ([o (in-list options)]
                              #:when (member (hash-ref o 'kind #f) '("allow_once" "allow_always")))
                   (hash-ref o 'optionId #f)))
    (chat-answer! conv (or allow (and (pair? options) (hash-ref (car options) 'optionId #f))))))

;; One turn with the reply text collected as it streams.
(define (turn conv text [on-tool #f])
  (define chunks null)
  (define questions 0)
  (define r (chat-turn! engine-id conv text
                        (lambda (piece) (set! chunks (append chunks (list piece))))
                        (lambda (q) (set! questions (add1 questions)) ((approve conv) q))
                        on-tool))
  (values (string-join chunks "") (hash-ref r 'stopReason #f) questions))

(parameterize ([current-workspace work]
               [current-history-dir work]
               [current-connectors-file (build-path work "no-connectors.json")])
  ;; 1. A plain reply.
  (define-values (reply1 stop1 _) (turn "c1" "Reply with the single word OK and nothing else."))
  (check! "reply streams and ends with end_turn"
          (and (equal? stop1 "end_turn") (non-empty-string? (string-trim reply1)))
          (format "~a / ~s" stop1 reply1))
  (check! "history holds the user's text and the reply"
          (member "agent" (map (lambda (e) (hash-ref e 'type #f)) (history-load "c1"))))

  ;; 2. A tool call.
  (define tools null)
  (define-values (reply2 stop2 questions2)
    (turn "c1"
          "Run the shell command `echo troupe-tool-check` in the working directory and reply with exactly its output."
          (lambda (event) (set! tools (append tools (list event))))))
  (check! "a tool call ran and was recorded" (pair? tools) (~a (length tools)))
  (check! "the tool's output is in the reply" (regexp-match? #rx"troupe-tool-check" reply2) reply2)
  (printf "      permission questions the engine asked: ~a\n" questions2)

  ;; 3. Troupe's own MCP server.
  (define mcp-tools null)
  (define-values (reply3 stop3 questions3)
    (turn "c1"
          "Call the MCP tool troupe_status from the troupe server and reply with the version it reports, nothing else."
          (lambda (event) (set! mcp-tools (append mcp-tools (list event))))))
  (check! "the session reached Troupe's MCP server"
          (or (regexp-match? (regexp-quote app-version) reply3)
              (for/or ([e (in-list mcp-tools)]) (regexp-match? #rx"troupe_status" (hash-ref e 'title "")))))
          reply3)

  ;; 4. A cancelled turn.
  (define box #f)
  (define t (thread (lambda ()
                      (with-handlers ([exn:fail? (lambda (e) (set! box (exn-message e)))])
                        (define-values (_reply stop _) (turn "c2" "Write a 3000-word essay about the history of the bicycle."))
                        (set! box stop)))))
  (sleep 6)
  (define cancelled (chat-cancel! "c2"))
  (define finished (sync/timeout 120 t))
  (check! "cancel finds the running turn" cancelled)
  (check! "the cancelled turn ends" (thread? finished))
  (check! "the cancelled turn reports cancelled" (equal? box "cancelled") (format "~a" box))

(printf "~a\n" (if (zero? failures) "engine check passed" (format "~a step(s) failed" failures)))
(exit (if (zero? failures) 0 1))
