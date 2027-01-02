#lang racket/base

;; A turn on a headless engine: one process per turn, one JSON object
;; on stdout with the reply and the session to resume next time. ZCode's
;; command line is the only one here; its flags follow its --help.

(provide headless-turn!
         headless-cancel!)

(require json
         racket/port
         racket/string
         "acp.rkt")


(define processes (make-hash))       ; conversation -> subprocess

;; Runs one prompt and returns (hasheq 'text 'sessionId 'stopReason).
;; command is (program arg ...) up to the prompt; the prompt, the
;; working directory, the permission mode and the resumed session follow
;; it. extra-env is a list of (cons name value) added to the child's
;; environment.
(define (headless-turn! command text cwd session mode extra-env conversation)
  (define args
    (append (cdr command)
            (list "-p" text "--json" "--cwd" (path->string cwd) "--mode" mode "--no-color")
            (if session (list "--resume" session) '())))
  (define env (environment-variables-copy (current-environment-variables)))
  (for ([pair (in-list extra-env)])
    (environment-variables-set! env (string->bytes/utf-8 (car pair)) (string->bytes/utf-8 (cdr pair))))
  (define-values (proc out _in err)
    (parameterize ([current-environment-variables env]
                 ;; The engine gets a group of its own, so a kill ends
                 ;; whatever it started as well.
                 [subprocess-group-enabled #t])
      (apply subprocess #f #f #f (car command) args)))
  (hash-set! processes conversation proc)
  ;; stderr is drained while stdout is read, so a chatty process cannot
  ;; block on a full pipe.
  (define err-text (box ""))
  (define reader (thread (lambda () (set-box! err-text (port->string err)))))
  ;; stdout is read a piece at a time, so silence can be told from a
  ;; slow reply: no bytes for the idle timeout ends the process and the
  ;; reply is whatever arrived, marked as cut short.
  (define idle-killed? #f)
  (define out-text
    (with-handlers ([exn:fail? (lambda (e) (subprocess-kill proc #t) (raise e))])
      (with-output-to-string
       (lambda ()
         ;; A reader thread blocks on the next piece; the turn waits on
         ;; it a while at a time, so a silent engine is noticed.
         (define pieces (make-channel))
         (define reader-out
           (thread (lambda ()
                     (let copy ()
                       (define b (make-bytes 4096))
                       ;; read-bytes! waits for a full buffer or EOF on a
                       ;; pipe; this returns as soon as anything arrived.
                       (define n (read-bytes-avail! b out))
                       (channel-put pieces (if (eof-object? n) n (subbytes b 0 n)))
                       (when (exact-positive-integer? n) (copy))))))
         (let drain ()
           (define v (sync/timeout (acp-idle-timeout) pieces))
           (cond [(not v) (set! idle-killed? #t) (subprocess-kill proc #t)
                  ;; The ended engine closes stdout; what it wrote before
                  ;; that still counts.
                  (let end ([v (sync/timeout 10 pieces)])
                    (cond [(not v) (void)]
                          [(eof-object? v) (void)]
                          [else (write-bytes v (current-output-port) 0 (bytes-length v))
                                (end (sync/timeout 10 pieces))]))]
                 [(eof-object? v) (void)]
                 [else (write-bytes v (current-output-port) 0 (bytes-length v)) (drain)]))
         (kill-thread reader-out)))))
  (define result
    (with-handlers ([exn:fail? (lambda (e)
                                 (hash-remove! processes conversation)
                                 (raise (exn:fail (format "引擎没有回答：~a" (exn-message e)) (current-continuation-marks))))])
      (define _status (subprocess-wait proc))
      (define code (subprocess-status proc))
      (hash-remove! processes conversation)
      (thread-wait reader)
      (unless (or (zero? code) idle-killed?)
        (raise (exn:fail (string-trim (string-append (format "exit ~a: " code)
                                                     (suffix (unbox err-text) 400)))
                         (current-continuation-marks))))
      (define reply (parse-reply out-text))
      (if idle-killed? (hash-set reply 'stopReason "idle_timeout") reply)))
  (kill-thread reader)
  result)

;; The CLI prints a notice line before the JSON on some installs; the
;; reply is the first top-level object.
(define (parse-reply out-text)
  (define start (for/first ([i (in-naturals)] [ch (in-string out-text)] #:when (char=? ch #\{)) i))
  (unless start
    (raise (exn:fail (format "no JSON in output: ~a" (suffix out-text 400)) (current-continuation-marks))))
  (define j (with-handlers ([exn:fail? (lambda (e)
                                         (raise (exn:fail (format "unreadable reply: ~a" (suffix out-text 400))
                                                          (current-continuation-marks))))])
              (string->jsexpr (substring out-text start))))
  (unless (and (hash? j) (hash-ref j 'response #f))
    (raise (exn:fail (format "reply without a response: ~a" (suffix out-text 400)) (current-continuation-marks))))
  (hasheq 'text (hash-ref j 'response "")
          'sessionId (hash-ref j 'sessionId #f)
          'stopReason "end_turn"))

(define (suffix s n)
  (define t (string-trim s))
  (if (> (string-length t) n) (substring t (- (string-length t) n)) t))

;; Kills the process running a conversation's turn, if any.
(define (headless-cancel! conversation)
  (define proc (hash-ref processes conversation #f))
  (and proc (begin (subprocess-kill proc #t) (hash-remove! processes conversation) #t)))
