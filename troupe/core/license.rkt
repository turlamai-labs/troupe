#lang racket/base

;; Activation codes for the hosted service: the admin generates codes, a
;; user redeems one to open an account, and the code carries the account's
;; validity period. Real payment plugs into the generation step later;
;; the code is the seam between the store and this registry.

(require json
         racket/file
         racket/list
         racket/random
         racket/string
         (only-in "accounts.rkt" troupe-root account-expires account-set-expiry!))

(provide license-now
         license-create!
         license-list
         license-record
         license-usable?
         license-revoke!
         license-redeem!
         license-renew!
         license-value)

;; The clock the registry reads; tests advance it instead of sleeping.
(define license-now (make-parameter (current-seconds)))

(define (licenses-file) (build-path (troupe-root) "licenses.json"))

(define (read-registry)
  (if (file-exists? (licenses-file))
      (with-handlers ([exn:fail? (lambda (_) '())])
        (define j (string->jsexpr (file->string (licenses-file))))
        (if (hash? j) (hash-ref j 'codes '()) '()))
      '()))

(define (save! codes)
  (make-directory* (troupe-root))
  (define tmp (path-add-extension (licenses-file) ".tmp"))
  (with-output-to-file tmp #:exists 'replace
    (lambda () (display (jsexpr->string (hasheq 'codes codes)))))
  (rename-file-or-directory tmp (licenses-file) #t))

;; Unambiguous alphabet: no 0/O, 1/I or L, so a hand-read code cannot be
;; misread. Two groups of five characters, prefixed TRP-.
(define alphabet "ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

(define (random-group n)
  (list->string (for/list ([_ (in-range n)])
                  (string-ref alphabet (modulo (bytes-ref (crypto-random-bytes 1) 0)
                                               (string-length alphabet))))))

(define (make-code)
  (string-append "TRP-" (random-group 5) "-" (random-group 5)))

(define (code=? a b)
  (and (string? a) (string? b) (string=? (string-upcase a) (string-upcase b))))

(define (license-record code)
  (for/first ([c (in-list (read-registry))] #:when (code=? (hash-ref c 'code "") code)) c))

(define (license-list) (read-registry))

;; A code an account can still redeem or renew with: known, not revoked,
;; and not already consumed.
(define (license-usable? code)
  (define c (license-record code))
  (and c (not (hash-ref c 'revoked #f)) (not (hash-ref c 'redeemedBy #f))))

(define (update! code f)
  (define codes (read-registry))
  (define (match? c) (code=? (hash-ref c 'code "") code))
  (and (for/or ([c (in-list codes)] #:when (match? c)) #t)
       (begin (save! (map (lambda (x) (if (match? x) (f x) x)) codes)) #t)))

;; Creates one code valid for `days` days; returns the code string.
(define (license-create! days [note ""])
  (define code (make-code))
  (define record (hasheq 'code code 'days days 'note note
                         'created (license-now)
                         'redeemedBy #f 'redeemedAt #f 'revoked #f))
  (save! (append (read-registry) (list record)))
  code)

(define (license-revoke! code)
  (and (license-record code) (update! code (lambda (c) (hash-set c 'revoked #t)))))

;; Marks the code consumed and sets the account's expiry to now plus the
;; code's days. Returns the record, or #f when the code cannot be used.
(define (license-redeem! code account-id)
  (define c (license-record code))
  (and (license-usable? code)
       (let ([now (license-now)])
         (account-set-expiry! account-id (+ now (* (hash-ref c 'days) 86400)))
         (update! code (lambda (x) (hash-set* x 'redeemedBy account-id 'redeemedAt now)))
         (license-record code))))

;; Extends the account's expiry by the code's days from max(now, current
;; expiry), then consumes the code. Returns the record, or #f.
(define (license-renew! code account-id)
  (define c (license-record code))
  (and (license-usable? code)
       (let* ([now (license-now)]
              [current (or (account-expires account-id) 0)]
              [base (max now current)])
         (account-set-expiry! account-id (+ base (* (hash-ref c 'days) 86400)))
         (update! code (lambda (x) (hash-set* x 'redeemedBy account-id 'redeemedAt now)))
         (license-record code))))

;; The record in the page's shape.
(define (license-value c)
  (hasheq 'code (hash-ref c 'code)
          'days (hash-ref c 'days)
          'note (hash-ref c 'note "")
          'created (hash-ref c 'created 0)
          'redeemedBy (hash-ref c 'redeemedBy #f)
          'redeemedAt (hash-ref c 'redeemedAt #f)
          'revoked (hash-ref c 'revoked #f)))
