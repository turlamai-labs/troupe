#lang racket/base

;; Troupe desktop engine — the typed API surface (glaze.rktd
;; schema-module) over the operation table. The desktop routes and the
;; CLI end in the same handlers; this module only adds the session shell
;; (app meta, update check, shell appearance).

(require glaze
         glaze/api-macros
         glaze/types
         keel/error
         keel/operation
         racket/string
         (prefix-in core: "../../troupe/core/version.rkt")
         (prefix-in members: "../../troupe/core/members.rkt")
         (only-in "../../troupe/core/chat.rkt" chat-turn! chat-cancel! chat-answer!)
         (only-in "../../troupe/core/connectors.rkt" load-connectors save-connectors! connector-value)
         (only-in "../../troupe/core/artifacts.rkt" artifacts artifact-read)
         "../../troupe/core/schedules.rkt"
         (prefix-in settings: "../../troupe/core/settings.rkt")
         (prefix-in sys: glaze/sys/main)
         (only-in "../../troupe/core/history.rkt" history-entries history-summary history-load history-rename! history-delete!)
         (only-in "../../troupe/engines/status.rkt" engine-statuses)
         (only-in "../../troupe/core/lark.rkt" lark-status lark-configure! lark-unbind! lark-reload!)
         "../../troupe/core/ops.rkt"
         "updater.rkt")

(provide api
         troupe-app-id
         app-version
         troupe-members
         apply-shell-appearance
         set-shell-appearance-setter!)

(define troupe-app-id "io.glaze.Troupe")
(define app-version core:app-version)

;; The members the shell shows; archived ones stay in the file only.
(define (troupe-members)
  (map members:member->app-value (members:active-members (members-now))))

;; The engine a member thinks with; unknown ids fall back to the first member.
(define (member-engine-id id)
  (define all (members-now))
  (define m (or (for/first ([m (in-list all)] #:when (equal? (members:member-id m) id)) m)
                (car all)))
  (members:member-engine m))

;; The member's standing text, or empty for an unknown member.
(define (member-instructions id)
  (define all (members-now))
  (define m (for/first ([m (in-list all)] #:when (equal? (members:member-id m) id)) m))
  (if m (members:member-instructions m) ""))

;; ---------- notifications -----------------------------------------------------
;; A question from an engine is the one thing worth a desktop
;; notification. The owner can turn it off, and quiet hours (23:00 to
;; 08:00 local) hold it back; the question still waits in the app.
(define (notify-owner! member-id title)
  (when (settings:setting-ref "notify.device" #t)
    (define h (date-hour (seconds->date (current-seconds))))
    (unless (and (settings:setting-ref "notify.quiet" #f) (or (>= h 23) (< h 8)))
      (define m (for/first ([m (in-list (members-now))] #:when (equal? (members:member-id m) member-id)) m))
      (with-handlers ([exn:fail? void])
        (sys:notify! (format "Troupe · ~a" (if m (members:member-name m) member-id))
                     (if (and (string? title) (> (string-length title) 0)) title "The agent waits for you"))))))

;; ---------- schedules ------------------------------------------------------
;; One runner for the whole app. A due schedule runs one turn in a
;; conversation of its own through the same chat path the page uses;
;; the reply lands in the history and the sidebar picks it up.
(define schedule-run!
  (make-parameter (lambda (member conversation prompt)
                    (chat-turn! (member-engine-id member) conversation prompt void #f #f (member-instructions member)))))
(define schedules-box (start-scheduler! (lambda (m c p) ((schedule-run!) m c p))))

;; ---------- Lark channel ------------------------------------------------
;; One long connection for the whole app, brought up from the stored
;; settings at start and restarted whenever the Channels page saves.
(lark-reload!)

;; ---------- shell appearance ------------------------------------------
;; The page's theme choice reaches the native title bar through this
;; setter so the two never disagree (design-standard §11).

(define shell-appearance-setter (make-parameter void))

(define (set-shell-appearance-setter! setter)
  (shell-appearance-setter setter))

(define (apply-shell-appearance mode)
  (define normalized
    (cond [(member mode '("system" "light" "dark")) mode]
          [else #f]))
  (if normalized
      (begin ((shell-appearance-setter) normalized)
             (hasheq 'ok #t 'mode normalized))
      (hasheq 'ok #f 'error "unknown mode" 'mode mode)))

;; ---------- routes -----------------------------------------------------

(define-api-routes api
  [(GET "api/health" #:returns (grecord "Health" "ok" GBool
                                        "version" GString))
   (health)
   (hasheq 'ok #t 'version app-version)]

  [(POST "api/app/meta" #:returns GValue)
   (app-meta)
   (hasheq 'name "Troupe" 'version app-version)]

  [(POST "api/members" #:returns GValue)
   (members)
   (hasheq 'ok #t 'members (troupe-members))]

  ;; What the engine page shows: whether each engine can start here and
  ;; the version it reports.
  [(POST "api/engines" #:returns GValue)
   (engines)
   (hasheq 'ok #t 'engines (engine-statuses))]

  ;; MCP servers the owner registered; a new engine session gets them all.
  [(POST "api/connectors" #:returns GValue)
   (connectors)
   (hasheq 'ok #t 'connectors (map connector-value (load-connectors)))]

  [(POST "api/connectors/save" #:returns GValue)
   (connectors-save [connectors GValue])
   (hasheq 'ok #t 'connectors (map connector-value (save-connectors! (body-list connectors 'connectors "connectors"))))]

  ;; One member at a time: create, change settings, archive. These call
  ;; the same operations the CLI and the MCP server call, so two surfaces
  ;; editing different members never overwrite each other.
  [(POST "api/members/create" #:returns GValue)
   (members-create [fields GValue])
   (member-result (call-operation troupe-operations "members.create" (body-map fields)))]

  [(POST "api/members/update" #:returns GValue)
   (members-update [fields GValue])
   (member-result (call-operation troupe-operations "members.update" (body-map fields)))]

  [(POST "api/members/archive" #:returns GValue)
   (members-archive [id GString])
   (member-result (call-operation troupe-operations "members.archive" (hash "id" id)))]

  [(POST "api/app/set-appearance" #:returns GValue)
   (app-set-appearance [mode GString "system"])
   (apply-shell-appearance mode)]

  [(POST "api/app/update-check" #:returns GValue)
   (app-update-check)
   ;; Family notify-and-open semantics: a failed check degrades to "up
   ;; to date", never to a less-verified claim.
   (let ([candidate (check-update-signed app-version)])
     (if candidate
         (hasheq 'ok #t 'update-available #t
                 'version (hash-ref candidate 'version)
                 'url (hash-ref candidate 'url))
         (hasheq 'ok #t 'update-available #f)))]

  ;; One turn, streamed: "chunk" carries a piece of the reply as it
  ;; arrives, "done" ends the turn, "error" ends it without a reply.
  [(POST "api/chat" #:returns GValue)
   (chat [agent GString] [conversation GString] [text GString])
   (event-stream-response
    (lambda (send)
      (with-handlers ([exn:fail? (lambda (e) (send 'error (hasheq 'message (exn-message e))))])
        (define result (chat-turn! (member-engine-id agent) conversation text
                                   (lambda (piece) (send 'chunk (hasheq 'text piece)))
                                   (lambda (question) (notify-owner! agent (hash-ref question 'title "")) (send 'question question))
                                   (lambda (tool) (send 'tool tool)) (member-instructions agent)))
        (send 'done (hasheq 'stopReason (hash-ref result 'stopReason "end_turn"))))))]

  [(POST "api/chat/cancel" #:returns GValue)
   (chat-cancel [conversation GString])
   (hasheq 'ok #t 'cancelled (and (chat-cancel! conversation) #t))]

  [(POST "api/chat/answer" #:returns GValue)
   (chat-answer [conversation GString] [optionId GString])
   (hasheq 'ok #t 'answered (and (chat-answer! conversation optionId) #t))]

  ;; Every stored conversation for the sidebar, newest first. Each one
  ;; carries the member that owns it: the member whose engine answered.
  [(POST "api/conversations" #:returns GValue)
   (conversations)
   (hasheq 'ok #t
           'conversations (for/list ([e (in-list (history-entries))])
                            (define s (history-summary (car e)))
                            (define owner (for/or ([m (in-list (troupe-members))]
                                                   #:when (equal? (hash-ref m "engine") (hash-ref s 'engine)))
                                            (hash-ref m "id")))
                            (hash-set* s 'at (cdr e) 'agent (or owner "assistant"))))]

  ;; The events of one stored conversation, oldest first, as written.
  [(POST "api/history" #:returns GValue)
   (history [conversation GString])
   (hasheq 'ok #t 'events (history-load conversation))]

  ;; The owner names or removes a conversation.
  [(POST "api/conversations/rename" #:returns GValue)
   (conversations-rename [conversation GString] [title GString])
   (hasheq 'ok #t 'title (history-rename! conversation title))]

  [(POST "api/conversations/delete" #:returns GValue)
   (conversations-delete [conversation GString])
   (hasheq 'ok #t 'deleted (history-delete! conversation))]

  ;; Files engines left in conversation directories, and one of them
  ;; for the preview.
  [(POST "api/apps" #:returns GValue)
   (apps)
   (hasheq 'ok #t 'artifacts (artifacts))]

  [(POST "api/apps/file" #:returns GValue)
   (apps-file [conversation GString] [name GString])
   (define file (with-handlers ([exn:fail? (lambda (_) #f)]) (artifact-read conversation name)))
   (if file (hasheq 'ok #t 'file file) (hasheq 'ok #f))]

  ;; Schedules: the list the runner works from, replaced whole on save.
  ;; A kept id keeps its last run so saving does not re-run today's turn.
  [(POST "api/schedules" #:returns GValue)
   (schedules)
   (hasheq 'ok #t 'schedules (map schedule-value (unbox schedules-box)))]

  [(POST "api/schedules/save" #:returns GValue)
   (schedules-save [schedules GValue])
   (define old (unbox schedules-box))
   (define saved
     (for/list ([v (in-list (body-list schedules 'schedules "schedules"))])
       (define s (schedule-from-value v))
       (define prev (for/first ([o (in-list old)] #:when (equal? (schedule-id o) (schedule-id s))) o))
       (if prev (struct-copy schedule s [last (schedule-last prev)] [last-state (schedule-last-state prev)]) s)))
   (set-box! schedules-box saved)
   (save-schedules! saved)
   (hasheq 'ok #t 'schedules (map schedule-value saved))]

  ;; Owner preferences the Core reads (notifications and their quiet
  ;; hours); one key at a time.
  [(POST "api/settings" #:returns GValue)
   (settings)
   (hasheq 'ok #t 'settings (settings:settings-value))]

  [(POST "api/settings/save" #:returns GValue)
   (settings-save [key GString] [value GValue])
   (settings:setting-set! key value)
   (hasheq 'ok #t 'settings (settings:settings-value))]

  ;; The Lark channel: whether the long connection is up, who is bound
  ;; as the owner and which member answers. The secret is never returned.
  [(POST "api/lark" #:returns GValue)
   (lark)
   (hasheq 'ok #t 'lark (lark-status))]

  [(POST "api/lark/save" #:returns GValue)
   (lark-save [appId GString] [appSecret GString] [member GString] [enabled GBool])
   ;; An empty secret keeps the stored one, so the page can show the
   ;; form without the secret.
   (define secret (if (string=? (string-trim appSecret) "")
                      (settings:setting-ref "lark.appSecret" "")
                      appSecret))
   (lark-configure! appId secret member enabled)
   (hasheq 'ok #t 'lark (lark-status))]

  [(POST "api/lark/unbind" #:returns GValue)
   (lark-unbind)
   (hasheq 'ok #t 'lark (lark-unbind!))])

;; An object from the page with every key spelled as a string, which is
;; what the operation table's handlers read.
(define (body-map v)
  (if (hash? v)
      (for/hash ([(k value) (in-hash v)])
        (values (if (symbol? k) (symbol->string k) k) value))
      (hash)))

;; A member operation's result for the page: the member and the roster
;; it now shows, or the error code and message.
(define (member-result result)
  (if (call-result-ok? result)
      (hasheq 'ok #t 'member (call-result-value result) 'members (troupe-members))
      (hasheq 'ok #f
              'error (app-error-code (call-result-value result))
              'message (app-error-message (call-result-value result))
              'members (troupe-members))))

;; The page posts {key: [...]}; GValue may hand the object over with
;; symbol or string keys, so both spellings are accepted. A bare list is
;; taken as is.
(define (body-list v . keys)  (cond [(list? v) v]
        [(hash? v)
         (or (for/first ([k (in-list keys)] #:when (hash-has-key? v k))
               (define l (hash-ref v k))
               (and (list? l) l))
             '())]
        [else '()]))
