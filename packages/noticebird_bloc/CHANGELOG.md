## 0.11.0

New package: `NoticebirdBlocObserver` records the state changes of an app's
blocs and cubits as Noticebird breadcrumbs, one step a change, by the types of
the bloc, the event and the new state. The app adds details of its own
(`details`), names a bloc's type itself (`nameOf`), leaves a bloc out (`skip`)
and passes the observer it already has (`observer`).
