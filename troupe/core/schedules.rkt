#lang racket/base

;; Scheduled turns: at a local time, on given weekdays, An agent gets one
;; turn with a fixed prompt in a conversation of its own. The schedule
;; list is one JSON file; the runner is a thread that checks every half
;; minute. The run itself is injected, so the due logic is tested without
;; an engine.

(require json
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string)

(provide current-schedules-file
         (struct-out schedule)
         load-schedules
         save-schedules!
         schedule-value
         schedule-from-value
         schedule-due?
         schedule-today
         start-scheduler!)

(struct schedule (id agent every days at prompt app last last-state) #:transparent)

(define current-schedules-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "schedules.json")))

;; The wire value: string keys, JSON-shaped.
(define (schedule-value s)
  (hash "id" (schedule-id s)
        "agent" (schedule-agent s)
        "every" (schedule-every s)
        "days" (schedule-days s)
        "at" (schedule-at s)
        "prompt" (schedule-prompt s)
        "app" (schedule-app s)
        "last" (schedule-last s)
        "lastState" (schedule-last-state s)))

(define (get r key [default #f])
  (if (hash? r)
      (hash-ref r (string->symbol key) (lambda () (hash-ref r key default)))
      default))

;; A wire or stored record into a schedule. Unknown fields are ignored;
;; a bad shape falls back to the defaults so one bad line never takes
;; the list down.
(define (record->schedule r)
  (define (str key [default ""]) (define v (get r key)) (if (string? v) v default))
  (define days (let ([v (get r "days" '())]) (if (list? v) (filter exact-nonnegative-integer? v) '())))
  (schedule (str "id" "schedule")
            (str "agent" "assistant")
            (if (equal? (str "every" "daily") "weekly") "weekly" "daily")
            days
            (str "at" "09:00")
            (str "prompt")
            (str "app")
            (let ([v (get r "last" 0)]) (if (real? v) v 0))
            (str "lastState" "")))

(define schedule-from-value record->schedule)

(define (load-schedules)
  (define file (current-schedules-file))
  (with-handlers ([exn:fail? (lambda (_) '())])
    (define j (and (file-exists? file) (string->jsexpr (file->string file))))
    (if (list? j) (map record->schedule (filter hash? j)) '())))

(define (save-schedules! schedules)
  (define file (current-schedules-file))
  (make-directory* (path-only file))
  (define tmp (path-add-extension file ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda ()
      (display (jsexpr->string
                (map (lambda (s) (hasheq 'id (schedule-id s)
                                        'agent (schedule-agent s)
                                        'every (schedule-every s)
                                        'days (schedule-days s)
                                        'at (schedule-at s)
                                        'prompt (schedule-prompt s)
                                        'app (schedule-app s)
                                        'last (schedule-last s)
                                        'lastState (schedule-last-state s)))
                     schedules)))))
  (rename-file-or-directory tmp file #t))

;; Local date of a moment: seconds since midnight and the weekday (0 is
;; Sunday), from the machine's own clock setting.
(define (local-parts now)
  (define d (seconds->date now))
  (values (+ (* (date-hour d) 3600) (* (date-minute d) 60) (date-second d))
          (date-week-day d)))

;; "HH:MM" as seconds after midnight; a bad string is noon.
(define (at->seconds at)
  (define m (regexp-match #px"^\\s*(\\d{1,2}):(\\d{2})\\s*$" at))
  (if (and m)
      (let ([h (string->number (cadr m))] [mi (string->number (caddr m))])
        (if (and (< h 24) (< mi 60)) (+ (* h 3600) (* mi 60)) 43200))
      43200))

;; The moment a schedule is due today, or #f when it is not due today
;; (a weekday that is not selected). [now] is seconds.
(define (schedule-today s now)
  (define-values (since _wd) (local-parts now))
  (define day-start (- now since))
  (define at (+ day-start (at->seconds (schedule-at s))))
  (define wd (let-values ([(_ w) (local-parts now)]) w))
  (and (or (equal? (schedule-every s) "daily")
           (and (equal? (schedule-every s) "weekly") (member wd (schedule-days s))))
       at))

;; Due now when today's moment has passed and the last run was before it.
(define (schedule-due? s now)
  (define at (schedule-today s now))
  (and at (>= now at) (< (schedule-last s) at)))

;; The conversation a scheduled run writes to: one per schedule and day.
(define (schedule-conversation s now)
  (define d (seconds->date now))
  (format "sched-~a-~a~a~a" (schedule-id s)
          (date-year d) (~r (date-month d) #:min-width 2 #:pad-string "0")
          (~r (date-day d) #:min-width 2 #:pad-string "0")))

;; Starts the runner thread. run receives (agent conversation prompt schedule);
;; a schedule that names an app has its owner change the app instead of
;; running a conversation turn (the shell decides, from schedule-app).
;; and is called in its own thread; the schedule's last and lastState
;; are stored before the run starts so a restart does not run it twice.
(define (start-scheduler! run [store #f])
  (define schedules-box (or store (box (load-schedules))))
  (define (save!) (save-schedules! (unbox schedules-box)))
  (thread
   (lambda ()
     (let loop ()
       (define now (current-seconds))
       (for ([s (in-list (unbox schedules-box))])
         (when (schedule-due? s now)
           (define at (schedule-today s now))
           (define updated (struct-copy schedule s [last at] [last-state "running"]))
           (set-box! schedules-box (map (lambda (x) (if (equal? (schedule-id x) (schedule-id s)) updated x))
                                        (unbox schedules-box)))
           (with-handlers ([exn:fail? void]) (save!))
           (thread
            (lambda ()
              (define ok?
                (with-handlers ([exn:fail? (lambda (_) #f)])
                  (run (schedule-agent s) (schedule-conversation s now) (schedule-prompt s) s)
                  #t))
              (set-box! schedules-box
                        (map (lambda (x) (if (equal? (schedule-id x) (schedule-id s))
                                            (struct-copy schedule x [last-state (if ok? "ok" "failed")])
                                            x))
                             (unbox schedules-box)))
              (with-handlers ([exn:fail? void]) (save!))))))
       (sleep 30)
       (loop))))
  schedules-box)
