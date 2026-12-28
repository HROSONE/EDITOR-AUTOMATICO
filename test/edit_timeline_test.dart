import 'package:flutter_test/flutter_test.dart';
import 'package:editor_automatico/services/edit_timeline.dart';

void main() {
  group('EditTimeline', () {
    test('preserves speech margins and removes long silent gaps', () {
      final timeline = EditTimeline.fromSpeech(
        sourceDuration: const Duration(seconds: 10),
        speechRanges: const [
          TimeRange(Duration(seconds: 1), Duration(seconds: 2)),
          TimeRange(Duration(seconds: 5), Duration(seconds: 6)),
          TimeRange(Duration(seconds: 8), Duration(seconds: 9)),
        ],
      );

      expect(timeline.keepRanges, hasLength(3));
      expect(timeline.keepRanges.first.start, const Duration(milliseconds: 950));
      expect(timeline.keepRanges.first.end, const Duration(milliseconds: 2080));
      expect(timeline.removedRanges, hasLength(4));
      expect(timeline.outputDuration.inMilliseconds, lessThan(10000));
      expect(timeline.removedDuration.inMilliseconds, greaterThan(4000));
    });

    test('does not cut a video when VAD finds no speech', () {
      final timeline = EditTimeline.fromSpeech(
        sourceDuration: const Duration(seconds: 12),
        speechRanges: const [],
      );
      expect(timeline.keepRanges, const [TimeRange(Duration.zero, Duration(seconds: 12))]);
      expect(timeline.removedRanges, isEmpty);
    });

    test('maps timestamps across removed sections', () {
      final timeline = const EditTimeline(
        sourceDuration: Duration(seconds: 10),
        keepRanges: [
          TimeRange(Duration(seconds: 1), Duration(seconds: 3)),
          TimeRange(Duration(seconds: 6), Duration(seconds: 9)),
        ],
      );
      expect(timeline.mapToOutput(const Duration(seconds: 2)), const Duration(seconds: 1));
      expect(timeline.mapToOutput(const Duration(seconds: 7)), const Duration(seconds: 3));
      expect(timeline.mapToOutput(const Duration(seconds: 5)), const Duration(seconds: 2));
    });

    test('round-trips the timeline through JSON', () {
      final original = EditTimeline.fromSpeech(
        sourceDuration: const Duration(seconds: 10),
        speechRanges: const [TimeRange(Duration(seconds: 1), Duration(seconds: 3))],
      );
      final restored = EditTimeline.fromJson(
        Map<String, dynamic>.from(original.toJson()),
      );
      expect(restored.sourceDuration, original.sourceDuration);
      expect(restored.keepRanges, original.keepRanges);
    });
  });

  group('SrtCodec', () {
    test('parses and writes multiline SRT', () {
      const input = '1\n00:00:01,000 --> 00:00:02,500\nOlá mundo\nsegunda linha\n\n';
      final cues = SrtCodec.parse(input);
      expect(cues, hasLength(1));
      expect(cues.single.text, 'Olá mundo\nsegunda linha');
      expect(SrtCodec.parse(SrtCodec.write(cues)), hasLength(1));
    });

    test('retimes subtitles after removed pauses', () {
      final timeline = const EditTimeline(
        sourceDuration: Duration(seconds: 10),
        keepRanges: [
          TimeRange(Duration(seconds: 1), Duration(seconds: 3)),
          TimeRange(Duration(seconds: 6), Duration(seconds: 9)),
        ],
      );
      final cues = timeline.retimeCues([
        const SubtitleCueData(
          start: Duration(seconds: 6, milliseconds: 500),
          end: Duration(seconds: 7),
          text: 'Depois do corte',
        ),
      ]);
      expect(cues, hasLength(1));
      expect(cues.single.start, const Duration(seconds: 2, milliseconds: 500));
      expect(cues.single.end, const Duration(seconds: 3));
    });

    test('accepts dot or comma decimal separators', () {
      expect(SrtCodec.parseTimestamp('00:00:01.250'), const Duration(milliseconds: 1250));
      expect(SrtCodec.parseTimestamp('00:00:01,250'), const Duration(milliseconds: 1250));
    });

    test('converts voice detector times from hundredths of a second', () {
      // Valores reais do detector num vídeo de 22,9 s com fala de 1,38 s a 5,66 s.
      expect(vadRangeToTimeRange(const Duration(seconds: 138), const Duration(seconds: 566)),
        const TimeRange(Duration(milliseconds: 1380), Duration(milliseconds: 5660)));
    });
  });

  group('planSpeech', () {
    const vad = [
      TimeRange(Duration(seconds: 1), Duration(seconds: 5)),
      TimeRange(Duration(seconds: 9), Duration(seconds: 12)),
    ];
    RecognizedCue cue(int startMs, int endMs, String text, [double confidence = 0.9]) => RecognizedCue(
      start: Duration(milliseconds: startMs), end: Duration(milliseconds: endMs), text: text, confidence: confidence);

    test('caption times never cover the pause next to the speech', () {
      final plan = planSpeech(vad, [cue(0, 9000, 'primeira'), cue(9000, 12000, 'segunda')]);
      expect(plan.speech, vad);
      expect(plan.cues.first.start, const Duration(seconds: 1));
      expect(plan.cues.first.end, const Duration(seconds: 5));
      expect(plan.cues.last.start, const Duration(seconds: 9));
    });

    test('drops text invented in silence but keeps confident speech the detector missed', () {
      final plan = planSpeech(vad, [
        cue(1000, 5000, 'fala'), cue(15000, 17000, 'Legendas pela comunidade', 0.3), cue(20000, 21000, 'tchau', 0.9),
      ]);
      expect(plan.cues.map((c) => c.text), ['fala', 'tchau']);
      expect(plan.speech, [...vad, const TimeRange(Duration(seconds: 20), Duration(seconds: 21))]);
    });

    test('captions stay in order and never overlap', () {
      final plan = planSpeech(vad, [
        cue(500, 3000, 'Um dois.'), cue(2800, 3200, 'Três quatro.'), cue(5100, 8900, 'Cinco seis.'), cue(8800, 13000, 'Sete oito.'),
      ]);
      expect(plan.cues, hasLength(4));
      for (var i = 0; i < plan.cues.length; i++) {
        expect(plan.cues[i].end, greaterThan(plan.cues[i].start));
        if (i > 0) expect(plan.cues[i].start, greaterThanOrEqualTo(plan.cues[i - 1].end));
      }
    });

    test('a faster pace removes more and never cuts into speech', () {
      const speech = [
        TimeRange(Duration(milliseconds: 1000), Duration(milliseconds: 2000)),
        TimeRange(Duration(milliseconds: 2450), Duration(milliseconds: 4000)),
        TimeRange(Duration(milliseconds: 5200), Duration(milliseconds: 6000)),
      ];
      final removed = [for (final pace in CutPace.values)
        EditTimeline.fromSpeech(sourceDuration: const Duration(seconds: 8), speechRanges: speech, pace: pace)];
      expect(removed[0].removedDuration, lessThan(removed[1].removedDuration));
      expect(removed[1].removedDuration, lessThan(removed[2].removedDuration));
      for (final timeline in removed) {
        for (final range in speech) {
          expect(timeline.keepRanges.any((k) => k.start <= range.start && k.end >= range.end), isTrue);
        }
      }
    });
  });

  test('frame rate falls on the nearest common one', () {
    expect(pickFrameRate('2997/100').expression, '30000/1001');
    expect(pickFrameRate('150000/5003').expression, '30000/1001');
    expect(pickFrameRate('60/1').expression, '60');
    expect(pickFrameRate('0/0').expression, '30');
    expect(pickFrameRate(null).expression, '30');
  });

  test('cuts land exactly on frames', () {
    final timeline = const EditTimeline(sourceDuration: Duration(seconds: 5), keepRanges: [
      TimeRange(Duration(milliseconds: 1010), Duration(milliseconds: 2003)),
    ]).snappedToFrames(30);
    for (final value in [timeline.keepRanges.single.start, timeline.keepRanges.single.end]) {
      final frames = value.inMicroseconds * 30 / 1000000;
      expect((frames - frames.round()).abs(), lessThan(0.001));
    }
  });
}
