## 0.11.1

Moves with `noticebird_native` 0.11.1. No change in this package.

## 0.11.0

New package: `NoticebirdBlocObserver` records the state changes of an app's
blocs and cubits as Noticebird breadcrumbs, one step a change, by the types of
the bloc, the event and the new state, and their failures, one step an error: the
bloc that failed, the types of the error and its state, and the last event it
received. It reports no error itself. The app adds details of its own
(`details`), names a bloc's type itself (`nameOf`), leaves a bloc out (`skip`)
and passes the observer it already has (`observer`).
