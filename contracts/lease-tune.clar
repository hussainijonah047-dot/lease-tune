;; LeaseTune - NFT Music Album Leasing Platform
;; Enables temporary ownership model for music albums

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-duration (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-lease-expired (err u106))
(define-constant err-lease-not-active (err u107))
(define-constant err-invalid-price (err u108))
(define-constant err-album-unavailable (err u109))
(define-constant err-transfer-failed (err u110))
(define-constant err-withdrawal-failed (err u111))
(define-constant err-invalid-params (err u112))

(define-constant platform-fee-percent u5)
(define-constant min-lease-duration u144) ;; ~1 day in blocks
(define-constant max-lease-duration u52560) ;; ~365 days in blocks
(define-constant transfer-fee u1000000) ;; 1 STX in microSTX

;; Data Variables
(define-data-var album-nonce uint u0)
(define-data-var lease-nonce uint u0)
(define-data-var platform-balance uint u0)

;; Data Maps

;; Album storage with comprehensive metadata
(define-map albums
  { album-id: uint }
  {
    artist: principal,
    title: (string-ascii 100),
    price-per-block: uint,
    min-duration: uint,
    max-duration: uint,
    total-supply: uint,
    active-leases: uint,
    created-at: uint,
    is-available: bool
  }
)

;; Lease tracking with detailed information
(define-map leases
  { lease-id: uint }
  {
    album-id: uint,
    lessee: principal,
    start-block: uint,
    end-block: uint,
    total-cost: uint,
    is-active: bool,
    renewed-count: uint
  }
)

;; Track leases by user and album
(define-map user-album-leases
  { user: principal, album-id: uint }
  { lease-id: uint }
)

;; Artist earnings tracking
(define-map artist-balances
  { artist: principal }
  { balance: uint }
)

;; Album statistics
(define-map album-stats
  { album-id: uint }
  {
    total-leases: uint,
    total-revenue: uint,
    current-active: uint
  }
)

;; User lease history count
(define-map user-lease-count
  { user: principal }
  { count: uint }
)

;; Private Functions

;; Calculate platform fee from total amount
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount platform-fee-percent) u100)
)

;; Calculate artist payment after platform fee
(define-private (calculate-artist-payment (amount uint))
  (- amount (calculate-platform-fee amount))
)

;; Update artist balance
(define-private (add-to-artist-balance (artist principal) (amount uint))
  (let
    (
      (current-balance (default-to { balance: u0 } (map-get? artist-balances { artist: artist })))
      (new-balance (+ (get balance current-balance) amount))
    )
    (map-set artist-balances { artist: artist } { balance: new-balance })
    new-balance
  )
)

;; Update album statistics
(define-private (update-album-stats (album-id uint) (revenue uint) (active-change int))
  (let
    (
      (current-stats (default-to 
        { total-leases: u0, total-revenue: u0, current-active: u0 }
        (map-get? album-stats { album-id: album-id })
      ))
      (new-active (if (>= active-change 0)
        (+ (get current-active current-stats) (to-uint active-change))
        (- (get current-active current-stats) (to-uint (* active-change -1)))
      ))
    )
    (map-set album-stats 
      { album-id: album-id }
      {
        total-leases: (+ (get total-leases current-stats) u1),
        total-revenue: (+ (get total-revenue current-stats) revenue),
        current-active: new-active
      }
    )
    true
  )
)

;; Increment user lease count
(define-private (increment-user-lease-count (user principal))
  (let
    (
      (current-count (default-to { count: u0 } (map-get? user-lease-count { user: user })))
    )
    (map-set user-lease-count { user: user } { count: (+ (get count current-count) u1) })
    true
  )
)

;; Public Functions

;; Register a new album for leasing
(define-public (register-album 
  (title (string-ascii 100))
  (price-per-block uint)
  (min-duration uint)
  (max-duration uint)
  (total-supply uint)
  )
  (let
    (
      (album-id (+ (var-get album-nonce) u1))
    )
    (asserts! (> price-per-block u0) err-invalid-price)
    (asserts! (>= min-duration min-lease-duration) err-invalid-duration)
    (asserts! (<= max-duration max-lease-duration) err-invalid-duration)
    (asserts! (> max-duration min-duration) err-invalid-duration)
    (asserts! (> total-supply u0) err-invalid-params)
    
    (map-set albums
      { album-id: album-id }
      {
        artist: tx-sender,
        title: title,
        price-per-block: price-per-block,
        min-duration: min-duration,
        max-duration: max-duration,
        total-supply: total-supply,
        active-leases: u0,
        created-at: stacks-block-height,
        is-available: true
      }
    )
    
    (var-set album-nonce album-id)
    (ok album-id)
  )
)

;; Lease an album for specified duration
(define-public (lease-album (album-id uint) (duration uint))
  (let
    (
      (album (unwrap! (map-get? albums { album-id: album-id }) err-not-found))
      (lease-id (+ (var-get lease-nonce) u1))
      (total-cost (* (get price-per-block album) duration))
      (platform-fee (calculate-platform-fee total-cost))
      (artist-payment (calculate-artist-payment total-cost))
      (end-block (+ stacks-block-height duration))
    )
    ;; Validations
    (asserts! (get is-available album) err-album-unavailable)
    (asserts! (>= duration (get min-duration album)) err-invalid-duration)
    (asserts! (<= duration (get max-duration album)) err-invalid-duration)
    (asserts! (< (get active-leases album) (get total-supply album)) err-album-unavailable)
    (asserts! (is-none (map-get? user-album-leases { user: tx-sender, album-id: album-id })) err-already-exists)
    
    ;; Transfer payment from user
    (try! (stx-transfer? total-cost tx-sender (as-contract tx-sender)))
    
    ;; Update artist balance
    (add-to-artist-balance (get artist album) artist-payment)
    
    ;; Update platform balance
    (var-set platform-balance (+ (var-get platform-balance) platform-fee))
    
    ;; Create lease record
    (map-set leases
      { lease-id: lease-id }
      {
        album-id: album-id,
        lessee: tx-sender,
        start-block: stacks-block-height,
        end-block: end-block,
        total-cost: total-cost,
        is-active: true,
        renewed-count: u0
      }
    )
    
    ;; Map user to lease
    (map-set user-album-leases
      { user: tx-sender, album-id: album-id }
      { lease-id: lease-id }
    )
    
    ;; Update album active leases count
    (map-set albums
      { album-id: album-id }
      (merge album { active-leases: (+ (get active-leases album) u1) })
    )
    
    ;; Update statistics
    (update-album-stats album-id total-cost 1)
    (increment-user-lease-count tx-sender)
    
    (var-set lease-nonce lease-id)
    (ok lease-id)
  )
)

;; Renew an existing lease
(define-public (renew-lease (lease-id uint) (additional-duration uint))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (album (unwrap! (map-get? albums { album-id: (get album-id lease) }) err-not-found))
      (renewal-cost (* (get price-per-block album) additional-duration))
      (platform-fee (calculate-platform-fee renewal-cost))
      (artist-payment (calculate-artist-payment renewal-cost))
      (new-end-block (+ (get end-block lease) additional-duration))
    )
    ;; Validations
    (asserts! (is-eq (get lessee lease) tx-sender) err-unauthorized)
    (asserts! (get is-active lease) err-lease-not-active)
    (asserts! (> (get end-block lease) stacks-block-height) err-lease-expired)
    (asserts! (>= additional-duration (get min-duration album)) err-invalid-duration)
    
    ;; Transfer renewal payment
    (try! (stx-transfer? renewal-cost tx-sender (as-contract tx-sender)))
    
    ;; Update balances
    (add-to-artist-balance (get artist album) artist-payment)
    (var-set platform-balance (+ (var-get platform-balance) platform-fee))
    
    ;; Update lease
    (map-set leases
      { lease-id: lease-id }
      (merge lease {
        end-block: new-end-block,
        total-cost: (+ (get total-cost lease) renewal-cost),
        renewed-count: (+ (get renewed-count lease) u1)
      })
    )
    
    ;; Update statistics
    (update-album-stats (get album-id lease) renewal-cost 0)
    
    (ok new-end-block)
  )
)

;; Terminate lease early with partial refund
(define-public (terminate-lease (lease-id uint))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (album (unwrap! (map-get? albums { album-id: (get album-id lease) }) err-not-found))
      (blocks-used (- stacks-block-height (get start-block lease)))
      (total-duration (- (get end-block lease) (get start-block lease)))
      (blocks-remaining (- (get end-block lease) stacks-block-height))
      (refund-amount (/ (* (get total-cost lease) blocks-remaining) total-duration))
    )
    ;; Validations
    (asserts! (is-eq (get lessee lease) tx-sender) err-unauthorized)
    (asserts! (get is-active lease) err-lease-not-active)
    (asserts! (< stacks-block-height (get end-block lease)) err-lease-expired)
    
    ;; Process refund
    (try! (as-contract (stx-transfer? refund-amount tx-sender (get lessee lease))))
    
    ;; Deactivate lease
    (map-set leases
      { lease-id: lease-id }
      (merge lease { is-active: false, end-block: stacks-block-height })
    )
    
    ;; Update album active leases
    (map-set albums
      { album-id: (get album-id lease) }
      (merge album { active-leases: (- (get active-leases album) u1) })
    )
    
    ;; Remove user-album mapping
    (map-delete user-album-leases { user: tx-sender, album-id: (get album-id lease) })
    
    ;; Update statistics
    (update-album-stats (get album-id lease) u0 -1)
    
    (ok refund-amount)
  )
)

;; Transfer lease to another user
(define-public (transfer-lease (lease-id uint) (new-lessee principal))
  (let
    (
      (lease (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (album-id (get album-id lease))
    )
    ;; Validations
    (asserts! (is-eq (get lessee lease) tx-sender) err-unauthorized)
    (asserts! (get is-active lease) err-lease-not-active)
    (asserts! (> (get end-block lease) stacks-block-height) err-lease-expired)
    (asserts! (is-none (map-get? user-album-leases { user: new-lessee, album-id: album-id })) err-already-exists)
    
    ;; Transfer fee payment
    (try! (stx-transfer? transfer-fee tx-sender (as-contract tx-sender)))
    (var-set platform-balance (+ (var-get platform-balance) transfer-fee))
    
    ;; Remove old mapping
    (map-delete user-album-leases { user: tx-sender, album-id: album-id })
    
    ;; Create new mapping
    (map-set user-album-leases
      { user: new-lessee, album-id: album-id }
      { lease-id: lease-id }
    )
    
    ;; Update lease lessee
    (map-set leases
      { lease-id: lease-id }
      (merge lease { lessee: new-lessee })
    )
    
    ;; Update user counts
    (increment-user-lease-count new-lessee)
    
    (ok true)
  )
)

;; Artist withdraws accumulated earnings
(define-public (withdraw-earnings)
  (let
    (
      (balance-data (unwrap! (map-get? artist-balances { artist: tx-sender }) err-not-found))
      (amount (get balance balance-data))
    )
    (asserts! (> amount u0) err-withdrawal-failed)
    
    ;; Transfer earnings to artist
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    
    ;; Reset artist balance
    (map-set artist-balances { artist: tx-sender } { balance: u0 })
    
    (ok amount)
  )
)

;; Update album pricing
(define-public (update-album-price (album-id uint) (new-price-per-block uint))
  (let
    (
      (album (unwrap! (map-get? albums { album-id: album-id }) err-not-found))
    )
    (asserts! (is-eq (get artist album) tx-sender) err-unauthorized)
    (asserts! (> new-price-per-block u0) err-invalid-price)
    
    (map-set albums
      { album-id: album-id }
      (merge album { price-per-block: new-price-per-block })
    )
    
    (ok true)
  )
)

;; Toggle album availability
(define-public (toggle-album-availability (album-id uint))
  (let
    (
      (album (unwrap! (map-get? albums { album-id: album-id }) err-not-found))
    )
    (asserts! (is-eq (get artist album) tx-sender) err-unauthorized)
    
    (map-set albums
      { album-id: album-id }
      (merge album { is-available: (not (get is-available album)) })
    )
    
    (ok (not (get is-available album)))
  )
)

;; Platform owner withdraws platform fees
(define-public (withdraw-platform-fees)
  (let
    (
      (amount (var-get platform-balance))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> amount u0) err-withdrawal-failed)
    
    (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
    (var-set platform-balance u0)
    
    (ok amount)
  )
)

;; Read-Only Functions

;; Get album details
(define-read-only (get-album-details (album-id uint))
  (map-get? albums { album-id: album-id })
)

;; Get lease information
(define-read-only (get-lease-info (lease-id uint))
  (map-get? leases { lease-id: lease-id })
)

;; Get artist balance
(define-read-only (get-artist-balance (artist principal))
  (default-to { balance: u0 } (map-get? artist-balances { artist: artist }))
)

;; Check if lease is currently active
(define-read-only (is-lease-active (lease-id uint))
  (match (map-get? leases { lease-id: lease-id })
    lease (and 
      (get is-active lease)
      (> (get end-block lease) stacks-block-height)
    )
    false
  )
)

;; Get user's active lease for an album
(define-read-only (get-user-album-lease (user principal) (album-id uint))
  (map-get? user-album-leases { user: user, album-id: album-id })
)

;; Calculate lease cost for duration
(define-read-only (calculate-lease-cost (album-id uint) (duration uint))
  (match (map-get? albums { album-id: album-id })
    album (ok (* (get price-per-block album) duration))
    err-not-found
  )
)

;; Get album statistics
(define-read-only (get-album-stats (album-id uint))
  (default-to 
    { total-leases: u0, total-revenue: u0, current-active: u0 }
    (map-get? album-stats { album-id: album-id })
  )
)

;; Get user lease count
(define-read-only (get-user-lease-count (user principal))
  (default-to { count: u0 } (map-get? user-lease-count { user: user }))
)

;; Get platform balance
(define-read-only (get-platform-balance)
  (var-get platform-balance)
)

;; Get current album nonce
(define-read-only (get-album-nonce)
  (var-get album-nonce)
)

;; Get current lease nonce
(define-read-only (get-lease-nonce)
  (var-get lease-nonce)
)

;; Check if user has active lease for album
(define-read-only (has-active-lease (user principal) (album-id uint))
  (match (map-get? user-album-leases { user: user, album-id: album-id })
    mapping (is-lease-active (get lease-id mapping))
    false
  )
)

