#lang racket/base

;; An application is a web page or small site an agent built for the
;; owner: a record with a name, what it is for, the agent that owns it,
;; the conversation it was built in and the directory it lives in. The
;; files in the conversation's working directory stay the truth; a
;; version is a copy kept when they change, so the owner can go back.
;;
;; Two ways to make one, as Octopus does: register a directory the agent
;; already wrote (`from`), or hand a brief to the owning agent and let
;; it build in its own turn (`brief`). A change request is the same
;; turn with the app's directory named.
;;
;; This module is domain state only. The turn it starts goes through a
;; parameter so nothing here knows which engine runs or how it is
;; logged in; the operation table (ops.rkt) supplies it.

(require json
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         (only-in "artifacts.rkt" artifact-describe)
         (only-in "app-manifest.rkt" read-manifest app-manifest-links app-manifest-tools app-link-target app-link-describe app-tool-name app-tool-description app-tool-input-schema app-tool-endpoint)
         (only-in "history.rkt" current-history-dir)
         (only-in "account-id.rkt" current-apps-file current-account current-workspace-id)
         (only-in "accounts.rkt" account-snapshot restore-snapshot
                  account-ids account-workspaces with-workspace))

(provide string-keys
(struct-out application)
         application-states
         current-apps-file
         current-app-build-turn!
         apps-load
         apps-store!
         apps-listed
         apps-all
         apps-reset!
         find-app
         app-scope
         application->value
         application-source-path
         application-entry-path
         application-read
         application-sync!
         application-create!
         application-change!
         application-retry!
         current-app-can-run?
         apps-reconcile!
         apps-reconcile-all!
         turn-running?
         application-update!
         application-restore!
         application-set-archived!
         application-set-pinned!
         apps-pinned
         application-slug
         source-valid?)

(struct application (id name description icon agent conversation source status version versions stamp [archived #:mutable] [pinned #:mutable] error)
  #:transparent
  #:guard
  (lambda (id name description icon agent conversation source status version versions stamp archived pinned error who)
    (for ([value (in-list (list id name agent conversation source status))]
          [label (in-list '("id" "name" "agent" "conversation" "source" "status"))])
      (unless (string? value)
        (raise-argument-error who (format "string for ~a" label) value)))
    (for ([value (in-list (list id name agent conversation source))]
          [label (in-list '("id" "name" "agent" "conversation" "source"))])
      (unless (positive? (string-length value))
        (raise-argument-error who (format "non-empty string for ~a" label) value)))
    (unless (member status application-states)
      (raise-argument-error who "(or/c \"building\" \"waiting\" \"ready\" \"failed\")" status))
    (unless (exact-nonnegative-integer? version)
      (raise-argument-error who "non-negative integer" version))
    (unless (list? versions)
      (raise-argument-error who "list of versions" versions))
    (values id name description icon agent conversation source status version versions stamp archived pinned error)))

;; building: a turn that writes the files is running; waiting: no online
;; node can run the engine yet, the build starts when one comes up; ready:
;; the entry page exists; failed: nothing to open (the turn ended without
;; one, or it was interrupted).
(define application-states '("building" "waiting" "ready" "failed"))

;; Runs one turn for an agent in a conversation: (agent-id conversation
;; text). The operation table sets it to the chat path; nothing here
;; starts an engine.
(define current-app-build-turn!
  (make-parameter (lambda (agent conversation text)
                    (error 'app-build "no turn runner is configured"))))

;; Whether the owning agent can run a build turn right now: an online node
;; for a remote engine, or a local engine. The shell wires the real check;
;; tests stub it. #t by default so a plain caller runs the turn at once.
(define current-app-can-run?
  (make-parameter (lambda (agent) #t)))

;; App ids whose build/change turn thread is still running. A "building"
;; record with no entry here was interrupted (server restart, dead thread)
;; and is reconciled to failed instead of hanging at 制作中.
(define active-turns (make-hash))

(define (turn-running? id) (hash-has-key? active-turns id))

;; The custodian build threads run under: the server's, not a page
;; connection's, so the turn survives the response that started it.
(define app-custodian (current-custodian))

(define stored-apps (make-hash))   ;; apps file -> stored record list
;; The account and workspace each application id belongs to: the loopback
;; app server has no request scope of its own and reads the record
;; through this.
(define app-scopes (make-hash))
(define scope-parameters (list current-account current-workspace-id current-apps-file current-history-dir))
(define (remember-app-scope! a)
  (hash-set! app-scopes (application-id a)
             (for/list ([p (in-list scope-parameters)]) (cons p (p)))))
;; The parameter values that were in force where the application was
;; loaded, as a list to parameterize with.
(define (app-scope id) (hash-ref app-scopes id #f))

(define (apps-dir)
  (build-path (path-only (current-apps-file)) "apps"))

;; A stored record back into an app; a missing or damaged field falls
;; back to a safe value so one bad line never hides the others.
(define (record->app r)
  (define (get key [default #f])
    (if (hash? r)
        (hash-ref r (string->symbol key) (lambda () (hash-ref r key default)))
        default))
  (define (get-string key [default ""]) (let ([v (get key)]) (if (string? v) v default)))
  (define (num v [default 0]) (if (exact-nonnegative-integer? v) v default))
  (define (field h key [default #f])
    (hash-ref h (string->symbol key) (lambda () (hash-ref h key default))))
  (application (get-string "id" "app")
       (get-string "name" "App")
       (get-string "description")
       (get-string "icon")
       (get-string "agent")
       (get-string "conversation")
       (get-string "source" "index.html")
       (let ([s (get-string "status")]) (if (member s application-states) s "failed"))
       (num (get "version"))
       (for/list ([v (in-list (let ([vs (get "versions")]) (if (list? vs) vs '())))]
                  #:when (hash? v))
         (list (num (field v "v" 1) 1)
               (num (field v "at"))
               (let ([note (field v "note" "")]) (if (string? note) note ""))))
       (get-string "stamp")
       (and (get "archived" #f) #t)
       (let ([p (get "pinned" #f)]) (and p (real? p) p))
       (let ([v (get "error" "")]) (if (string? v) v ""))))

(define (application->record a)
  (hash 'id (application-id a)
        'name (application-name a)
        'description (application-description a)
        'icon (application-icon a)
        'agent (application-agent a)
        'conversation (application-conversation a)
        'source (application-source a)
        'status (application-status a)
        'version (application-version a)
        'versions (for/list ([v (in-list (application-versions a))])
                    (hash 'v (list-ref v 0) 'at (list-ref v 1) 'note (list-ref v 2)))
        'stamp (application-stamp a)
        'archived (application-archived a)
        'pinned (application-pinned a)
        'error (application-error a)))

;; The canonical wire value, with string keys.
(define (application->value a)
  (hash "id" (application-id a)
        "name" (application-name a)
        "description" (application-description a)
        "icon" (application-icon a)
        "agent" (application-agent a)
        "conversation" (application-conversation a)
        "source" (application-source a)
        "status" (application-status a)
        "version" (application-version a)
        "versions" (for/list ([v (in-list (application-versions a))])
                     (hash "v" (list-ref v 0) "at" (list-ref v 1) "note" (list-ref v 2)))
        "archived" (application-archived a)
        "pinned" (application-pinned a)
        "error" (application-error a)
        ;; What the app's troupe.json offers, read from the live files.
        "links" (app-links-value a)
        "tools" (app-tools-value a)))

;; The manifest of the live files, or nothing when the directory is
;; not there (yet): an app under construction has no files to read.
(define (live-manifest a)
  (define p (application-source-path a))
  (and (directory-exists? p) (read-manifest p)))

(define (app-links-value a)
  (define m (live-manifest a))
  (if m
      (for/list ([l (in-list (app-manifest-links m))])
        (hash "target" (app-link-target l) "describe" (app-link-describe l)))
      '()))

(define (app-tools-value a)
  (define m (live-manifest a))
  (if m
      (for/list ([t (in-list (app-manifest-tools m))])
        (hash "name" (app-tool-name t)
              "description" (app-tool-description t)
              "inputSchema" (string-keys (app-tool-input-schema t))
              "endpoint" (app-tool-endpoint t)))
      '()))

;; The manifest is read with symbol keys; every Core value goes out
;; with string keys.
(define (string-keys v)
  (cond [(hash? v) (for/hash ([(k x) (in-hash v)]) (values (if (symbol? k) (symbol->string k) k) (string-keys x)))]
        [(list? v) (map string-keys v)]
        [else v]))

(define (apps-load)
  (define file (current-apps-file))
  (and (file-exists? file)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (string->jsexpr (file->string file)))
         (and (list? j) (for/list ([r (in-list j)] #:when (hash? r)) (record->app r))))))

;; The file is replaced whole after the new content is complete.
(define (save-apps! apps)
  (define file (current-apps-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (map application->record apps)))))
  (rename-file-or-directory tmp file #t))

;; The record store: every change replaces one app in the list and writes
;; the whole file, so two surfaces editing different apps never overwrite
;; each other's app. The list is cached per apps file so one account's
;; apps do not leak into another workspace.
(define (apps-store! a)
  (define others (for/list ([o (in-list (apps-all))] #:unless (string=? (application-id o) (application-id a))) o))
  (define saved (append others (list a)))
  (hash-set! stored-apps (current-apps-file) saved)
  (remember-app-scope! a)
  (save-apps! saved)
  a)

(define (apps-all)
  (define file (current-apps-file))
  (unless (hash-has-key? stored-apps file)
    (define loaded (apps-load))
    (hash-set! stored-apps file (or loaded '()))
    (for-each remember-app-scope! (hash-ref stored-apps file)))
  (hash-ref stored-apps file))

;; Forgets what was loaded, so the next read loads the stored records
;; again; tests use it to start from their own file.
(define (apps-reset!)
  (hash-clear! stored-apps)
  (hash-clear! app-scopes))

(define (apps-listed)
  (filter (lambda (a) (not (application-archived a))) (apps-all)))

(define (find-app id)
  (for/first ([a (in-list (apps-all))] #:when (string=? (application-id a) id)) a))

;; The directory part of a name for ids and for the directory a brief
;; builds in: lower-case letters and digits joined by dashes.
(define (application-slug name)
  (define parts (regexp-match* #rx"[a-z0-9]+" (string-downcase name)))
  (if (null? parts) "app" (string-join parts "-")))

(define (fresh-application-id name taken)
  (let loop ([candidate (application-slug name)] [n 2])
    (if (member candidate taken)
        (loop (format "~a-~a" (application-slug name) n) (add1 n))
        candidate)))

;; A source is a relative path inside the conversation's directory:
;; no absolute path, no "..", no empty part.
(define (source-valid? source)
  (and (string? source)
       (positive? (string-length (string-trim source)))
       (not (string-prefix? source "/"))
       (not (string-prefix? source "\\"))
       (not (regexp-match? #rx"^[A-Za-z]:" source))
       (for/and ([part (in-list (regexp-split #rx"[/\\]" source))])
         (and (not (member part '("" "." "..")))
              (not (string=? part ""))))))

(define (application-source-path a)
  (build-path (current-history-dir) (application-conversation a)
              (apply build-path (regexp-split #rx"[/\\]" (application-source a)))))

;; The page that opens: index.html inside a directory, or the file
;; itself when the source is one.
(define (application-entry-path a)
  (define p (application-source-path a))
  (cond [(directory-exists? p) (build-path p "index.html")]
        [(file-exists? p) p]
        [else #f]))

(define (entry-exists? a)
  (define p (application-entry-path a))
  (and p (file-exists? p) p))

;; What the files look like right now: every file under the source
;; with its size and time, in a fixed order, so a change anywhere in
;; the site is seen. Capped so a huge tree cannot stall a listing.
(define max-stamp-files 500)

(define (files-under p)
  (if (directory-exists? p)
      (let loop ([dir p] [acc '()])
        (define entries
          (with-handlers ([exn:fail? (lambda (_) '())]) (directory-list dir)))
        (for/fold ([acc acc]) ([e (in-list entries)])
          (define q (build-path dir e))
          (cond [(>= (length acc) max-stamp-files) acc]
                [(directory-exists? q) (loop q acc)]
                [(file-exists? q) (cons (cons (find-relative-path p q) q) acc)]
                [else acc])))
      (if (file-exists? p) (list (cons (string->path ".") p)) '())))

(define (source-stamp a)
  (define p (application-source-path a))
  (string-join
   (sort (for/list ([pair (in-list (files-under p))])
           (format "~a:~a:~a" (path->string (car pair))
                   (with-handlers ([exn:fail? (lambda (_) 0)]) (file-size (cdr pair)))
                   (with-handlers ([exn:fail? (lambda (_) 0)]) (file-or-directory-modify-seconds (cdr pair)))))
         string<?)
   "|"))

;; The copy of one version: the whole source tree under
;; apps/<id>/v<n>/, made once and never changed after.
(define (snapshot! a)
  (define dest (build-path (apps-dir) (application-id a) (format "v~a" (application-version a))))
  (define src (application-source-path a))
  (with-handlers ([exn:fail? void])
    (make-directory* dest)
    (cond [(directory-exists? src)
           (for ([pair (in-list (files-under src))])
             (define to (build-path dest (car pair)))
             (make-directory* (path-only to))
             (copy-file (cdr pair) to #t))]
          [(file-exists? src) (copy-file src (build-path dest (path->string (file-name-from-path src))) #t)]))
  dest)

(define (version-dir a v)
  (build-path (apps-dir) (application-id a) (format "v~a" v)))

;; Brings one app up to date with its files: a change since the last
;; look is kept as a new version; a missing entry page is a failure.
;; An app under construction is left alone, its turn finishes it.
(define (application-sync! a [note ""])
  (cond [(application-archived a) a]
        [(string=? (application-status a) "building") a]
        [else
         (define entry (entry-exists? a))
         (if (not entry)
             (apps-store! (struct-copy application a [status "failed"]
                                       [error (format "no entry page in ~a" (application-source a))]))
             (let ([stamp (source-stamp a)])
               (if (string=? stamp (application-stamp a))
                   (if (string=? (application-status a) "ready") a (apps-store! (struct-copy application a [status "ready"] [error ""])))
                   (let* ([n (add1 (application-version a))]
                          [next (struct-copy application a
                                             [status "ready"] [error ""]
                                             [version n] [stamp stamp]
                                             [versions (cons (list n (current-seconds) note) (application-versions a))])])
                     (snapshot! next)
                     (apps-store! next)))))]))

;; The file the owner opens: the live entry page, or one kept version.
(define (application-read a [version #f])
  (define (kept-entry d)
    (define index (build-path d "index.html"))
    (if (file-exists? index)
        index
        (let ([live (application-entry-path a)])
          (and live (build-path d (file-name-from-path live))))))
  (define p (cond [(exact-positive-integer? version) (let ([d (version-dir a version)])
                                                       (and (directory-exists? d) (kept-entry d)))]
                  [else (entry-exists? a)]))
  (and p (file-exists? p) (artifact-describe p (path->string (file-name-from-path p)))))

;; What an app may add beyond static pages: a small local backend and
;; the tools it offers to agents, in Troupe's own contract (close to
;; Octopus's, so a page written for either needs little change).
(define backend-contract
  "Optional backend, only when the app needs to keep state or do work a page cannot: \
add \"troupe.json\" at the app root and a start script. troupe.json lists the tools: \
{\"tools\": [{\"name\": \"snake_case_name\", \"description\": \"what it does\", \
\"input_schema\": {\"type\": \"object\", \"properties\": {...}, \"required\": [...]}, \
\"endpoint\": \"api/name\"}]} (at most 8; a link the page may open is {\"target\": \"page.html\", \"describe\": \"...\"} under \"links\"). \
The start script is \"start.sh\" (macOS, Linux) or \"start.cmd\" (Windows), both when the app is for every platform: \
it starts a plain HTTP server on 127.0.0.1 listening on the port in the environment variable PORT, and keeps running. \
The page reaches the backend through relative paths (fetch(\"api/name\")); same origin, nothing else to configure. \
A tool call arrives as POST /api/<name> with a JSON body {\"tool\", \"arguments\", \"card_id\", \"session_id\"} and the header X-Troupe-App-Token \
(whose value is the environment variable TROUPE_APP_TOKEN; answer 403 when they differ); \
the answer is JSON {\"text\": \"what the agent reads\", \"structuredContent\": {...}?, \"card\": {...}?}. A card is shown to the person by Troupe in its own look, so it is plain data: {\"title\", \"subtitle\", \"text\", \"fields\": {name: value}, \"items\": [{\"title\", \"text\"}], \"link\": \"page.html\"}, never HTML. \
Keep files in APP_DATA_DIR (persists) and APP_RUNTIME_DIR (temporary), never anywhere else. A backend may also ask Troupe with the same token header: GET $TROUPE_AGENT_API/agents lists the agents it may address; POST $TROUPE_AGENT_API/ask {\"prompt\", \"agent\"?, \"conversation\"?} runs one turn and answers {\"conversation\", \"agent\", \"text\"}; GET or POST $TROUPE_NOTIFY_API {\"title\", \"body\"?, \"quiet\"?} tells the person, at most 10 times an hour. Agents it asks run with the owner's engines, so ask only for what the person would want asked. \
An optional \"install.sh\" / \"install.cmd\" runs once before the first start; keep dependencies to what is already installed. \
The page itself is still shown in a sandbox that cannot reach Troupe's own pages.")

(define (build-prompt a brief)
  (format "Build the web application \"~a\" as a static site in the directory \"~a\" inside this working directory (create it if it does not exist). The entry page is \"~a/index.html\", self-contained: inline CSS and JavaScript, nothing loaded from the network.~a~a~a\n\nWhen it is done, reply with one line on what was built. Keep every file of the application inside that directory."
          (application-name a) (application-source a) (application-source a)
          (if (string=? (application-description a) "") "" (format "\nWhat it is for: ~a.\n" (application-description a)))
          (if (string=? brief "") "" (format "\nThe request:\n~a\n" brief))
          backend-contract))

(define (change-prompt a text)
  (format "Change the web application \"~a\" whose files are in the directory \"~a\" inside this working directory (entry page \"~a/index.html\"). Keep it self-contained: inline CSS and JavaScript, nothing loaded from the network.\n\nThe request:\n~a\n\n~a\n\nWhen it is done, reply with one line on what changed. Keep every file of the application inside that directory."
          (application-name a) (application-source a) (application-source a) text backend-contract))

;; Runs a build or change turn on its own and finishes the app when the
;; turn ends: the files are the truth, so the result is read back from
;; the directory. Errors of the turn are kept on the app for the page.
;; The outcome is recorded even if the app was archived in the meantime.
(define (run-application-turn! a text note)
  (define id (application-id a))
  (define agent (application-agent a))
  (define conversation (application-conversation a))
  ;; Capture the account/workspace scope before the thread: the build turn
  ;; and its outcome write back to this account's files, not the defaults.
  (define snapshot (account-snapshot (current-account) (current-workspace-id)))
  (hash-set! active-turns id #t)
  ;; The build outlives the request that started it: a thread under the
  ;; connection's custodian is shut down with the response before it runs.
  (parameterize ([current-custodian app-custodian])
   (thread
   (lambda ()
     (dynamic-wind
      void
      (lambda ()
        (restore-snapshot snapshot
          (lambda ()
            (define outcome
              (with-handlers ([exn:fail? (lambda (e) (exn-message e))])
                ((current-app-build-turn!) agent conversation text)
                #f))
            (define current (find-app id))
            (when current
              (cond [outcome (apps-store! (struct-copy application current [status "failed"] [error outcome]))]
                    [else
                     ;; Inspect the files through a non-archived copy so the
                     ;; outcome is recorded even when the app was archived in
                     ;; the meantime; the archived flag is then put back.
                     (define archived (application-archived current))
                     (define probe (struct-copy application current [archived #f] [status "ready"]))
                     (define synced (application-sync! probe note))
                     (define next (struct-copy application synced [archived archived]))
                     (apps-store!
                      (if (string=? (application-status next) "failed")
                          (struct-copy application next [error (format "the turn ended without an entry page in ~a" (application-source a))])
                          next))])))))
      (lambda () (hash-remove! active-turns id)))))))

;; A "building" record with no running turn was interrupted (server restart,
;; archived mid-turn, dead thread): mark it failed with a retry prompt.
;; Called at server start and on every apps listing.
(define (apps-reconcile!)
  (for ([a (in-list (apps-all))])
    (when (string=? (application-status a) "building")
      (unless (turn-running? (application-id a))
        (apps-store! (struct-copy application a [status "failed"] [error "构建被中断，请重试"]))))))

;; Reconcile every account's workspaces, not just the one the caller's
;; scope points at: a build interrupted by a restart sits in its own file.
(define (apps-reconcile-all!)
  (for ([account (in-list (account-ids))])
    (for ([ws (in-list (map (lambda (w) (hash-ref w 'id "")) (account-workspaces account)))])
      (when (not (string=? ws ""))
        (with-workspace account ws (lambda () (apps-reconcile!)))))))

;; Stores the record as building and starts its turn when an engine can
;; run it right now; otherwise it waits for an online node.
(define (start-or-wait! a prompt note)
  (if ((current-app-can-run?) (application-agent a))
      (let ([building (apps-store! (struct-copy application a [status "building"] [error ""]))])
        (run-application-turn! building prompt note)
        building)
      (apps-store! (struct-copy application a [status "waiting"] [error ""]))))

;; Pick a name not already in use: `base`, then `base 2`, `base 3`, …
(define (unique-name base taken)
  (let loop ([candidate base] [n 2])
    (if (for/or ([t (in-list taken)]) (string-ci=? (string-trim t) (string-trim candidate)))
        (loop (format "~a ~a" base n) (add1 n))
        candidate)))

;; A new application. Exactly one of `from` (a directory the agent
;; already wrote, relative to the conversation's directory) and `brief`
;; (what to build, handed to the owning agent). Returns the app or an
;; error symbol: 'name-taken, 'bad-source, 'no-way. A blank name defaults
;; to 新应用 and is auto-numbered on collision; an explicit duplicate is
;; still refused.
(define (application-create! name description icon agent conversation from brief)
  (define taken (map application-name (apps-all)))
  (define blank? (string=? (string-trim name) ""))
  (cond [(and (not blank?) (for/or ([n (in-list taken)]) (string-ci=? (string-trim n) (string-trim name)))) 'name-taken]
        [(and from (not (source-valid? from))) 'bad-source]
        [(and (not from) (not brief)) 'no-way]
        [else
         (define nm (if blank? (unique-name "新应用" taken) (string-trim name)))
         (define source (or from (format "apps/~a" (application-slug nm))))
         (define id (fresh-application-id nm (map application-id (apps-all))))
         (define a (application id nm (or description "") (or icon "") agent conversation source
                               (if from "ready" "building") 0 '() "" #f #f ""))
         (define stored
           (if from
               (application-sync! (apps-store! a))
               (start-or-wait! a (build-prompt a brief) "built from the brief")))
         stored]))

;; A change request: the owning agent gets one turn in the app's
;; conversation with the request and the directory named.
(define (application-change! a text)
  (start-or-wait! a (change-prompt a text) ""))

;; Re-runs the build prompt for a failed or waiting (interrupted) app.
;; Returns the app, or 'not-retryable while it is building or ready.
(define (application-retry! a)
  (cond [(member (application-status a) '("failed" "waiting"))
         (define next (start-or-wait! a (build-prompt a "") ""))
         (or (find-app (application-id a)) next)]
        [else 'not-retryable]))

;; New settings, and optionally a new source directory: the live files
;; are then kept as a version before the new ones are looked at.
(define (application-update! a #:name [name #f] #:description [description #f] #:icon [icon #f] #:from [from #f])
  (cond [(and from (not (source-valid? from))) 'bad-source]
        [(and name
              (for/or ([o (in-list (apps-all))]
                       #:unless (string=? (application-id o) (application-id a)))
                (string-ci=? (application-name o) (string-trim name))))
         'name-taken]
        [else
         (define current (if (and from (not (string=? from (application-source a))))
                             (begin (application-sync! a) (find-app (application-id a)))
                             a))
         (application-sync! (apps-store!
                     (struct-copy application current
                                  [name (or name (application-name current))]
                                  [description (if description description (application-description current))]
                                  [icon (if icon icon (application-icon current))]
                                  [source (if from from (application-source current))]
                                  ;; A new source is looked at afresh.
                                  [stamp (if from "" (application-stamp current))])))]))

;; Puts a kept version back as the live files; the restored state is
;; itself kept as the next version.
(define (application-restore! a version)
  (define src (version-dir a version))
  (define dest (application-source-path a))
  (cond [(not (directory-exists? src)) 'not-found]
        [else
         (with-handlers ([exn:fail:filesystem? (lambda (e) 'bad-source)])
           (make-directory* dest)
           (for ([pair (in-list (files-under src))])
             (define to (build-path dest (car pair)))
             (make-directory* (path-only to))
             (copy-file (cdr pair) to #t))
           (application-sync! (apps-store! (struct-copy application (find-app (application-id a)) [stamp ""]))
                      (format "restored from v~a" version)))]))

(define (application-set-archived! a archived)
  (apps-store! (struct-copy application a [archived archived])))

;; Pinning only changes where an app is shown: a pinned app is in the
;; sidebar too, in the order it was pinned; unpinned it still serves.
;; The stamp is when it was pinned, or #f.
(define (application-set-pinned! a at)
  (apps-store! (struct-copy application a [pinned at])))

(define (apps-pinned)
  (sort (filter application-pinned (apps-listed)) < #:key application-pinned))
