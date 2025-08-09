;; Decentralized Subscription Manager
;; A smart contract for managing recurring subscriptions on Stacks blockchain

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-UNAUTHORIZED (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-SUBSCRIPTION-INACTIVE (err u104))
(define-constant ERR-INSUFFICIENT-BALANCE (err u105))
(define-constant ERR-PAYMENT-OVERDUE (err u106))

;; Data Variables
(define-data-var next-subscription-id uint u1)
(define-data-var contract-balance uint u0)
(define-data-var current-timestamp uint u0)

;; Data Maps
(define-map subscriptions
  { subscription-id: uint }
  {
    provider: principal,
    subscriber: principal,
    amount: uint,
    interval: uint, ;; in seconds (e.g., 2592000 for 30 days)
    next-payment: uint, ;; timestamp
    active: bool,
    created-at: uint
  }
)

(define-map user-subscriptions
  { user: principal }
  { subscription-ids: (list 100 uint) }
)

(define-map provider-subscriptions
  { provider: principal }
  { subscription-ids: (list 100 uint) }
)

(define-map subscription-payments
  { subscription-id: uint, payment-index: uint }
  {
    amount: uint,
    paid-at: uint,
    timestamp: uint
  }
)

;; Helper Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (get-current-time)
  (var-get current-timestamp)
)

;; Update timestamp (should be called regularly by an external service)
(define-public (update-timestamp (new-timestamp uint))
  (begin
    (asserts! (>= new-timestamp (var-get current-timestamp)) ERR-INVALID-AMOUNT)
    (var-set current-timestamp new-timestamp)
    (ok true)
  )
)

;; Read-only Functions
(define-read-only (get-subscription (subscription-id uint))
  (map-get? subscriptions { subscription-id: subscription-id })
)

(define-read-only (get-user-subscriptions (user principal))
  (default-to { subscription-ids: (list) } 
              (map-get? user-subscriptions { user: user }))
)

(define-read-only (get-provider-subscriptions (provider principal))
  (default-to { subscription-ids: (list) }
              (map-get? provider-subscriptions { provider: provider }))
)

(define-read-only (get-contract-balance)
  (var-get contract-balance)
)

(define-read-only (is-payment-due (subscription-id uint))
  (match (get-subscription subscription-id)
    subscription
    (let ((current-time (get-current-time))
          (next-payment (get next-payment subscription)))
      (>= current-time next-payment))
    false
  )
)

;; Public Functions

;; Create a new subscription
(define-public (create-subscription (provider principal) (amount uint) (interval uint))
  (let ((subscription-id (var-get next-subscription-id))
        (current-time (get-current-time)))
    (begin
      (asserts! (> amount u0) ERR-INVALID-AMOUNT)
      (asserts! (> interval u0) ERR-INVALID-AMOUNT)
      (asserts! (> current-time u0) ERR-INVALID-AMOUNT) ;; Ensure timestamp is set
      
      ;; Create subscription record
      (map-set subscriptions
        { subscription-id: subscription-id }
        {
          provider: provider,
          subscriber: tx-sender,
          amount: amount,
          interval: interval,
          next-payment: (+ current-time interval),
          active: true,
          created-at: current-time
        }
      )
      
      ;; Add to user's subscription list
      (let ((user-subs (get subscription-ids (get-user-subscriptions tx-sender))))
        (map-set user-subscriptions
          { user: tx-sender }
          { subscription-ids: (unwrap! (as-max-len? (append user-subs subscription-id) u100) ERR-NOT-FOUND) }
        )
      )
      
      ;; Add to provider's subscription list
      (let ((provider-subs (get subscription-ids (get-provider-subscriptions provider))))
        (map-set provider-subscriptions
          { provider: provider }
          { subscription-ids: (unwrap! (as-max-len? (append provider-subs subscription-id) u100) ERR-NOT-FOUND) }
        )
      )
      
      ;; Increment subscription ID counter
      (var-set next-subscription-id (+ subscription-id u1))
      
      (ok subscription-id)
    )
  )
)

;; Make a subscription payment
(define-public (pay-subscription (subscription-id uint))
  (let ((subscription (unwrap! (get-subscription subscription-id) ERR-NOT-FOUND))
        (current-time (get-current-time)))
    (begin
      (asserts! (get active subscription) ERR-SUBSCRIPTION-INACTIVE)
      (asserts! (is-eq tx-sender (get subscriber subscription)) ERR-UNAUTHORIZED)
      (asserts! (is-payment-due subscription-id) ERR-PAYMENT-OVERDUE)
      
      ;; Transfer payment to provider
      (try! (stx-transfer? (get amount subscription) tx-sender (get provider subscription)))
      
      ;; Update next payment date
      (map-set subscriptions
        { subscription-id: subscription-id }
        (merge subscription { next-payment: (+ current-time (get interval subscription)) })
      )
      
      ;; Record payment
      (map-set subscription-payments
        { subscription-id: subscription-id, payment-index: current-time }
        {
          amount: (get amount subscription),
          paid-at: current-time,
          timestamp: current-time
        }
      )
      
      (ok true)
    )
  )
)

;; Cancel subscription (subscriber only)
(define-public (cancel-subscription (subscription-id uint))
  (let ((subscription (unwrap! (get-subscription subscription-id) ERR-NOT-FOUND)))
    (begin
      (asserts! (is-eq tx-sender (get subscriber subscription)) ERR-UNAUTHORIZED)
      (asserts! (get active subscription) ERR-SUBSCRIPTION-INACTIVE)
      
      ;; Deactivate subscription
      (map-set subscriptions
        { subscription-id: subscription-id }
        (merge subscription { active: false })
      )
      
      (ok true)
    )
  )
)

;; Update subscription amount (provider only)
(define-public (update-subscription-amount (subscription-id uint) (new-amount uint))
  (let ((subscription (unwrap! (get-subscription subscription-id) ERR-NOT-FOUND)))
    (begin
      (asserts! (is-eq tx-sender (get provider subscription)) ERR-UNAUTHORIZED)
      (asserts! (> new-amount u0) ERR-INVALID-AMOUNT)
      (asserts! (get active subscription) ERR-SUBSCRIPTION-INACTIVE)
      
      ;; Update subscription amount
      (map-set subscriptions
        { subscription-id: subscription-id }
        (merge subscription { amount: new-amount })
      )
      
      (ok true)
    )
  )
)

;; Pause/Resume subscription (subscriber only)
(define-public (toggle-subscription (subscription-id uint))
  (let ((subscription (unwrap! (get-subscription subscription-id) ERR-NOT-FOUND)))
    (begin
      (asserts! (is-eq tx-sender (get subscriber subscription)) ERR-UNAUTHORIZED)
      
      ;; Toggle active status
      (map-set subscriptions
        { subscription-id: subscription-id }
        (merge subscription { active: (not (get active subscription)) })
      )
      
      (ok (not (get active subscription)))
    )
  )
)

;; Batch payment for multiple subscriptions
(define-public (batch-pay-subscriptions (subscription-ids (list 10 uint)))
  (begin
    (map pay-subscription subscription-ids)
    (ok true)
  )
)

;; Emergency pause (contract owner only)
(define-public (emergency-pause-subscription (subscription-id uint))
  (let ((subscription (unwrap! (get-subscription subscription-id) ERR-NOT-FOUND)))
    (begin
      (asserts! (is-contract-owner) ERR-OWNER-ONLY)
      
      (map-set subscriptions
        { subscription-id: subscription-id }
        (merge subscription { active: false })
      )
      
      (ok true)
    )
  )
)

;; Get subscription status with payment info
(define-read-only (get-subscription-status (subscription-id uint))
  (match (get-subscription subscription-id)
    subscription
    (let ((payment-due (is-payment-due subscription-id))
          (current-time (get-current-time))
          (next-payment (get next-payment subscription)))
      (ok {
        subscription: subscription,
        payment-due: payment-due,
        seconds-until-payment: (if payment-due u0 (- next-payment current-time)),
        current-timestamp: current-time
      }))
    ERR-NOT-FOUND
  )
)

;; Initialize contract
(define-public (initialize)
  (begin
    (asserts! (is-contract-owner) ERR-OWNER-ONLY)
    (var-set contract-balance u0)
    (var-set current-timestamp u1640995200) ;; Default timestamp (Jan 1, 2022)
    (ok true)
  )
)