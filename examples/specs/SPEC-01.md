# SPEC-01 Health check

Goal: let the load balancer and uptime monitors know the app is alive.

- Route: `GET /healthz`
- Response: `200`, JSON `{"ok": true}`, no auth, no database call.
- Test: one test that calls the route and checks status and body.

Out of scope: readiness checks against the database (SPEC-07).
