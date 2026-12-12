# Production build

The generated `frontend/dist` must load through a same-origin API proxy and support login, CSRF-protected writes, and a representative M3 action.

## Sub-features

- PROD-01 Serve `frontend/dist` with SPA fallback.
- PROD-02 Proxy `/api` to the isolated gateway.
- PROD-03 Login and session cookies work without Vite.
- PROD-04 CSRF-protected create/repair action works.
- PROD-05 Console and Network have no blocking JavaScript error.

## How to get to it (user POV)

1. Build the frontend with `npm.cmd run build` after reviewing the dependency state.
2. Serve `frontend/dist` on a free local port using a verification-only static server.
3. Open the page, sign in as `student1`, open `物业报修`, and create a repair.
4. Confirm the result and the API response.

## Driving it with Playwright CLI

Preconditions: built `frontend/dist`, isolated gateway at `18171`, and no Vite proxy in front of the static page.

- Start a verification static server on a free port; its `/api` route must proxy to `18171`.
- Open `http://127.0.0.1:<port>` in Chromium and capture the login snapshot.
- Sign in and navigate to `物业报修`.
- Create a repair and capture `POST /api/repairs` status 201, the result card, and Console.

## Gotchas

- `vite preview` is not proof of the Docker/Nginx production deployment; it is only a local static-build check.
- Do not cache the old development bundle. Build from the current commit first.
- A static server that lacks SPA fallback or `/api` same-origin proxying does not exercise the real browser path.
