#lang racket/base

(require rackunit
         "../../troupe/core/net.rkt")

(define (roundtrip payload)
  (define frames (ws-frame-decode (ws-frame-encode #x2 payload #t)))
  (list (car frames) (cadr frames)))

;; A small frame carries its length in the second byte; the payload comes
;; back whole although it was masked on the way out.
(let ([r (roundtrip #"hello")])
  (check-equal? (length (car r)) 1)
  (check-equal? (cadr (caar r)) #x2)
  (check-equal? (caddr (caar r)) #"hello")
  (check-equal? (cadr r) #""))

;; Lengths above 125 and above 65535 use the 16- and 64-bit forms.
(check-equal? (caddr (caar (roundtrip (make-bytes 126 7)))) (make-bytes 126 7))
(check-equal? (caddr (caar (roundtrip (make-bytes 70000 1)))) (make-bytes 70000 1))

;; Several frames in one buffer, and a frame cut in two halves.
(define two (bytes-append (ws-frame-encode #x1 #"a" #t) (ws-frame-encode #x2 #"bc" #t)))
(check-equal? (length (car (ws-frame-decode two))) 2)
(define half (subbytes two 0 5))
(check-equal? (car (ws-frame-decode half)) '())

;; The client's masking is reversed so a server frame (unmasked) reads as
;; written, as in RFC 6455 §5.7.
(check-equal? (ws-accept-key "dGhlIHNhbXBsZSBub25jZQ==") "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
