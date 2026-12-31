import 'package:bloc/bloc.dart';

/// Whether there is a note. A report names these types, and never the text the
/// user typed.
sealed class NoteState {
  const NoteState();
}

final class NoteEmpty extends NoteState {
  const NoteEmpty();
}

final class NoteWritten extends NoteState {
  const NoteWritten(this.text);

  final String text;
}

final class NoteCubit extends Cubit<NoteState> {
  NoteCubit() : super(const NoteEmpty());

  void write(String text) =>
      emit(text.isEmpty ? const NoteEmpty() : NoteWritten(text));
}

/// What the user asked of the lab.
sealed class LabEvent {
  const LabEvent();
}

/// Ends the process, or blocks its main thread, with [run].
final class TriggerChosen extends LabEvent {
  const TriggerChosen(this.run);

  final void Function() run;
}

/// Starts the loop that never ends.
final class LoopChosen extends LabEvent {
  const LoopChosen();
}

sealed class LabState {
  const LabState();
}

final class LabReady extends LabState {
  const LabReady();
}

final class LabTriggered extends LabState {
  const LabTriggered();
}

final class LabLooping extends LabState {
  const LabLooping(this.round);

  final int round;
}

final class LabBloc extends Bloc<LabEvent, LabState> {
  LabBloc() : super(const LabReady()) {
    on<TriggerChosen>((event, emit) async {
      emit(const LabTriggered());
      // The steps are written at most every 500 ms: let this one land.
      await Future<void>.delayed(const Duration(seconds: 1));
      event.run();
    });
    // Each round is a microtask that makes the next, so the main thread never
    // gets to anything else: no frame, no timer, no tap.
    on<LoopChosen>((event, emit) async {
      for (var round = 1; !emit.isDone; round++) {
        emit(LabLooping(round));
        await null;
      }
    });
  }
}
