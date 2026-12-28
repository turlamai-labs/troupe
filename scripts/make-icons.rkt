#lang racket/base

;; The app icons from assets/icon-512.png, written in plain bytes so the
;; release pipeline needs no PowerShell, sips or iconutil:
;;
;;   racket scripts/make-icons.rkt ico    dist/Troupe.ico   (Windows)
;;   racket scripts/make-icons.rkt icns   dist/Troupe.icns  (macOS)
;;
;; Each size is a box average of the source pixels (premultiplied, so the
;; transparent edge does not pick up a dark halo). The ico embeds PNG
;; images, which Windows supports from Vista on; the icns embeds PNG
;; images for the sizes macOS asks for.

(require racket/class
         racket/cmdline
         racket/draw
         racket/file
         racket/runtime-path)

(define-runtime-path source-bitmap-path "../assets/icon-512.png")
(define-runtime-path dist-path "../dist")

(define source (read-bitmap source-bitmap-path))
(define source-w (send source get-width))
(define source-h (send source get-height))
(define source-pixels (make-bytes (* 4 source-w source-h)))
(send source get-argb-pixels 0 0 source-w source-h source-pixels)

;; The ARGB bytes of the source at (x, y), as four values.
(define (source-argb x y)
  (define i (* 4 (+ (* y source-w) x)))
  (values (bytes-ref source-pixels i)
          (bytes-ref source-pixels (+ i 1))
          (bytes-ref source-pixels (+ i 2))
          (bytes-ref source-pixels (+ i 3))))

;; A w x h image: every pixel is the alpha-weighted mean of the source
;; rectangle it covers.
(define (shrink w h)
  (define out (make-bytes (* 4 w h)))
  (for* ([y (in-range h)]
         [x (in-range w)])
    (define x0 (quotient (* x source-w) w))
    (define x1 (max (add1 x0) (quotient (* (add1 x) source-w) w)))
    (define y0 (quotient (* y source-h) h))
    (define y1 (max (add1 y0) (quotient (* (add1 y) source-h) h)))
    (define a 0) (define r 0) (define g 0) (define b 0)
    (for* ([sy (in-range y0 y1)]
           [sx (in-range x0 x1)])
      (define-values (sa sr sg sb) (source-argb sx sy))
      (set! a (+ a sa))
      (set! r (+ r (* sr sa)))
      (set! g (+ g (* sg sa)))
      (set! b (+ b (* sb sa))))
    (define i (* 4 (+ (* y w) x)))
    (define count (* (- x1 x0) (- y1 y0)))
    (define weight (if (= a 0) 1 a))
    (bytes-set! out i (quotient a count))
    (bytes-set! out (+ i 1) (quotient r weight))
    (bytes-set! out (+ i 2) (quotient g weight))
    (bytes-set! out (+ i 3) (quotient b weight)))
  out)

;; A PNG image of the given size, as bytes.
(define (png-bytes w h)
  (define bm (make-bitmap w h #t))
  (send bm set-argb-pixels 0 0 w h (shrink w h))
  (when (<= w 24) (draw-small-mark bm w))
  (define path (make-temporary-file "troupe-icon~a.png"))
  (send bm save-file path 'png)
  (begin0 (file->bytes path) (delete-file path)))

;; The title-bar icon is 16 px, where the rings of the full mark are
;; one pixel wide and the whole figure reads as noise. Up to 24 px the
;; box keeps its color and the mark becomes a hub: a center dot joined
;; by thick spokes to the three satellites, as solid dots.
(define (draw-small-mark bm size)
  (define dc (make-object bitmap-dc% bm))
  (define white (make-object color% 255 255 255))
  (define (at fx) (* size fx))
  (define hub-x (at 1/2)) (define hub-y (at 0.52))
  (define satellites (list (cons (at 1/2) (at 1/4)) (cons (at 0.28) (at 0.64)) (cons (at 0.72) (at 0.64))))
  (send dc set-smoothing 'aligned)
  (send dc set-pen (make-object pen% white (* size 0.13) 'solid 'round 'round))
  (send dc set-brush (make-object brush% white 'solid))
  (for ([s (in-list satellites)])
    (send dc draw-line hub-x hub-y (car s) (cdr s)))
  (send dc set-pen (make-object pen% white 0 'transparent))
  (for ([s (in-list satellites)])
    (define r (* size 0.11))
    (send dc draw-ellipse (- (car s) r) (- (cdr s) r) (* 2 r) (* 2 r)))
  (define hub-r (* size 0.16))
  (send dc draw-ellipse (- hub-x hub-r) (- hub-y hub-r) (* 2 hub-r) (* 2 hub-r))
  (send dc set-bitmap #f))

;; 20/24/28 px are what Windows asks for at 125%/150%/175% scaling; without
;; an exact image it upscales the 16 px one and the title-bar icon smears.
;; `raco exe --ico` drops them, so glaze's build writes the whole set into
;; the exe itself (glaze build.rkt, Windows leg).
(define ico-sizes '(16 20 24 28 32 48 64 128 256))
;; icns entry types by pixel size; the @2x entries repeat a size so
;; Retina screens get the larger one.
(define icns-types '((16 . "icp4") (32 . "icp5") (64 . "icp6") (128 . "ic07")
                     (256 . "ic08") (512 . "ic09")
                     (32 . "ic11") (64 . "ic12") (256 . "ic13") (512 . "ic14")))

(define (u16 v) (bytes (bitwise-and v 255) (arithmetic-shift v -8)))
(define (u16-be v) (bytes (arithmetic-shift v -8) (bitwise-and v 255)))
(define (u32 v)
  (bytes-append (u16 (bitwise-and v #xffff)) (u16 (arithmetic-shift v -16))))
(define (u32-be v)
  (bytes-append (u16-be (arithmetic-shift v -16)) (u16-be (bitwise-and v #xffff))))

;; ICONDIR, one ICONDIRENTRY per image, then the PNG of each in order.
(define (ico-bytes)
  (define images (for/list ([size (in-list ico-sizes)]) (png-bytes size size)))
  (define header (bytes-append (u16 0) (u16 1) (u16 (length images))))
  (define entries
    (let loop ([images images] [sizes ico-sizes]
               [offset (+ 6 (* 16 (length images)))])
      (if (null? images)
          '()
          (let ([image (car images)] [size (car sizes)])
            (cons (bytes-append (bytes (if (= size 256) 0 size) (if (= size 256) 0 size) 0 0)
                                (u16 1) (u16 32) (u32 (bytes-length image)) (u32 offset))
                  (loop (cdr images) (cdr sizes) (+ offset (bytes-length image))))))))
  (apply bytes-append header (append entries images)))

(define (icns-bytes)
  (define entries
    (for/list ([entry (in-list icns-types)])
      (define image (png-bytes (car entry) (car entry)))
      (bytes-append (string->bytes/latin-1 (cdr entry))
                     (u32-be (+ 8 (bytes-length image)))
                     image)))
  (define body (apply bytes-append entries))
  (bytes-append #"icns" (u32-be (+ 8 (bytes-length body))) body))

(define format
  (command-line
   #:args (format)
   (string-downcase format)))

(make-directory* dist-path)
(cond [(string=? format "ico") (display-to-file (ico-bytes) (build-path dist-path "Troupe.ico") #:exists 'replace)]
      [(string=? format "icns") (display-to-file (icns-bytes) (build-path dist-path "Troupe.icns") #:exists 'replace)]
      [else (raise-user-error 'make-icons "expected ico or icns, got ~a" format)])
