#lang racket/base

;; Schedules: a daily one is due once its time passed today and the last
;; run was before that moment; a weekly one only on a chosen weekday;
;; the runner runs a due schedule once and records the outcome.

(require racket/file
         rackunit
         "schedules.rkt")

(define file (make-temporary-file "troupe-schedules~a.json"))
(parameterize ([current-schedules-file file])
  (save-schedules! (list (schedule "s1" "assistant" "daily" '() "09:00" "digest" "" 0 "")))
  (define loaded (load-schedules))
  (check-equal? (length loaded) 1)
  (check-equal? (schedule-at (car loaded)) "09:00")
  ;; A schedule that names an app keeps it through save and load; one that
  ;; names none reads as the empty string (old records without the field).
  (save-schedules! (list (schedule "s0" "assistant" "daily" '() "09:00" "refresh" "app-7" 0 "")
                         (car loaded)))
  (check-equal? (map schedule-app (load-schedules)) '("app-7" ""))

  ;; A moment at 10:00 and one at 08:00 local today.
  (define now (current-seconds))
  (define d (seconds->date now))
  (define day-start (- now (+ (* (date-hour d) 3600) (* (date-minute d) 60) (date-second d))))
  (define ten (+ day-start (* 10 3600)))
  (define eight (+ day-start (* 8 3600)))
  (define s (car loaded))
  (check-true (schedule-due? s ten))
  (check-false (schedule-due? s eight))
  ;; Ran already today: not due again until tomorrow's moment.
  (check-false (schedule-due? (struct-copy schedule s [last (schedule-today s ten)]) ten))

  ;; Weekly on today's weekday: due; on another weekday: not due.
  (define wd (date-week-day (seconds->date ten)))
  (define other (if (= wd 6) 0 (add1 wd)))
  (check-true (schedule-due? (schedule "s2" "reviewer" "weekly" (list wd) "09:00" "x" "" 0 "") ten))
  (check-false (schedule-due? (schedule "s3" "reviewer" "weekly" (list other) "09:00" "x" "" 0 "") ten))

  ;; The runner: a due schedule runs once; the record keeps the outcome.
  (define ran '())
  (define sb (box (list (schedule "s4" "scout" "daily" '() "00:01" "hello" "app-7" 0 ""))))
  (define runner (start-scheduler! (lambda (m c p s) (set! ran (cons (list m c p (schedule-app s)) ran)) #t) sb))
  (define deadline (+ (current-seconds) 10))
  (let wait ()
    (when (and (null? ran) (< (current-seconds) deadline)) (sleep 0.2) (wait)))
  (check-equal? (length ran) 1)
  (check-equal? (map car ran) '("scout"))
  (check-equal? (map (lambda (r) (list-ref r 3)) ran) '("app-7"))
  (check-true (regexp-match? #px"^sched-s4-\\d{8}$" (cadr (car ran))))
  (define after (unbox sb))
  (check-equal? (schedule-last-state (car after)) "ok"))

(delete-file file)
