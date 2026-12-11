# SPEC-02 Server-side signup validation

Goal: never trust the browser for signup data.

- `email`: required, valid format, max 254 chars, stored lower-case.
- `password`: required, 12 to 128 chars.
- `name`: optional, max 80 chars, trimmed.
- On error: `400` with `{"errors": {"field": "message"}}`, one message per field.
- Tests: one passing case and one failing case per field, in `test/signup.test.js`.

Keep the existing route and response for valid input unchanged.
