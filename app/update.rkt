#lang racket/base

;; Update trust root for Troupe. The root lives in shared/update.rktd
;; (feed URL, application id, key id, public key file) so rotating the key is
;; a data change, not a code change. shared/engine/updater.rkt reads this
;; module; until scripts/update-keys.sh pins a key the entry points raise: an
;; unpinned client must not fetch anything.

(require net/base64
         racket/file
         racket/runtime-path
         racket/string
         crypto
         (only-in crypto/libcrypto libcrypto-factory))

;; Factory set pinned to libcrypto: the gmp factory kills packaged runtimes
;; on hosts without libgmp.
(crypto-factories (list libcrypto-factory))

(define-runtime-path config-path "../shared/update.rktd")
(define-runtime-path shared-dir "../shared")

(define (read-config)
  (call-with-input-file config-path read))

;; The public key file the config names, resolved relative to shared/.
;; #f until scripts/update-keys.sh pins one.
(define (public-key-path)
  (and (hash-ref (read-config) 'public-key #f)
       (build-path shared-dir (hash-ref (read-config) 'public-key))))

(define (trust-root-configured?)
  (define cfg (read-config))
  (and (hash-ref cfg 'feed-url #f)
       (hash-ref cfg 'key-id #f)
       (let ([key (public-key-path)])
         (and key (file-exists? key)))))

(define (application-id) (hash-ref (read-config) 'application-id))
(define (update-key-id) (hash-ref (read-config) 'key-id))
(define (feed-url) (hash-ref (read-config) 'feed-url))

;; SubjectPublicKeyInfo DER of the pinned key, base64 — the same text
;; scripts/update-keys.sh prints and the manifest self-check compares.
(define (update-public-key-b64)
  (define pem (file->string (public-key-path)))
  (define body
    (string-append* (for/list ([line (in-list (string-split pem "\n"))]
                              #:when (regexp-match? #px"^[A-Za-z0-9+/]+={0,2}$" (string-trim line)))
                     (string-trim line))))
  (string-trim (bytes->string/utf-8 (base64-encode (base64-decode (string->bytes/utf-8 body)) ""))))

(define (embedded-public-key)
  (datum->pk-key (base64-decode (string->bytes/utf-8 (update-public-key-b64)))
                 'SubjectPublicKeyInfo))

(provide trust-root-configured?
         application-id
         update-key-id
         feed-url
         public-key-path
         update-public-key-b64
         embedded-public-key)
