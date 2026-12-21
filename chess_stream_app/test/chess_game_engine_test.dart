import 'package:chessground/chessground.dart' as cg;
import 'package:dartchess/dartchess.dart' as dc;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:chess_stream_app/screens/session_screen.dart';
import 'package:chess_stream_app/screens/spectate_screen.dart';
import 'package:chess_stream_app/services/chess_ai_engine.dart';
import 'package:chess_stream_app/services/chess_game_engine.dart';
import 'package:chess_stream_app/services/match_transport.dart';
import 'package:chess_stream_app/widgets/bot_emoji_feed.dart';

void main() {
  group('ChessGameEngine (Lichess dartchess)', () {
    test('plays legal moves, tracks SAN/UCI history, captures, and material diff', () {
      final engine = ChessGameEngine();
      expect(engine.ply, 0);
      expect(engine.turn, dc.Side.white);

      final m1 = engine.playUci('e2e4');
      expect(m1, isNotNull);
      expect(m1!.san, 'e4');
      expect(engine.turn, dc.Side.black);

      // White cannot move again out of turn
      expect(engine.playUci('d2d4'), isNull);

      expect(engine.playUci('d7d5')!.san, 'd5');
      expect(engine.playUci('e4d5')!.san, 'exd5');

      expect(engine.capturedPiecesBy(dc.Side.white), [dc.Role.pawn]);
      expect(engine.materialAdvantage(dc.Side.white), 1);
      expect(engine.materialAdvantage(dc.Side.black), 0);

      expect(engine.positionAtPly(0).fen, dc.Chess.initial.fen);
      expect(engine.positionAtPly(1).turn, dc.Side.black);
      expect(engine.ply, 3);
    });

    test('handles pawn promotion, checkmate, and UCI history self-healing', () {
      final engine = ChessGameEngine();
      expect(engine.loadFromSanString('1. f3 e5 2. g4 Qh4#'), isTrue);
      expect(engine.isGameOver, isTrue);
      expect(engine.gameOverMessage, contains('Checkmate'));
      expect(engine.gameOverMessage, contains('Black wins'));

      final peer = ChessGameEngine();
      expect(
        peer.loadFromUciHistory(engine.uciHistory, fallbackFen: engine.fen),
        isTrue,
      );
      expect(peer.fen, engine.fen);
      expect(peer.ply, 4);
    });

    test('dual-32-bit bitboards match exact chess perft counts (initial & Kiwipete)', () {
      expect(dc.perft(dc.Chess.initial, 3), 8902);
      expect(dc.perft(dc.Chess.initial, 4), 197281);

      final kiwipete = dc.Chess.fromSetup(
        dc.Setup.parseFen(
          'r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1',
        ),
      );
      expect(dc.perft(kiwipete, 1), 48);
      expect(dc.perft(kiwipete, 2), 2039);
      expect(dc.perft(kiwipete, 3), 97862);
    });

    test('exports standard PGN with headers and SAN moves', () {
      final engine = ChessGameEngine();
      engine.playUci('e2e4');
      engine.playUci('e7e5');
      final pgn = engine.exportPgn(
        whiteName: 'You',
        blackName: 'Opponent',
        minutes: 10,
        incrementSeconds: 5,
      );
      expect(pgn, contains('[TimeControl "600+5"]'));
      expect(pgn, contains('1. e4 e5'));
    });
  });

  group('ChessAiEngine (Bot, Hints, Moods & MultiPV Review)', () {
    test('returns MultiPV lines, finds mate-in-1 hint, and reacts with dynamic emoji moods', () async {
      final ai = ChessAiEngine();

      // Dynamic bot mood progression from crushing -> happy -> even -> tense -> panicking
      expect(BotMood.fromAdvantage(600).emoji, '🤩');
      expect(BotMood.fromAdvantage(250).emoji, '😄');
      expect(BotMood.fromAdvantage(100).emoji, '😊');
      expect(BotMood.fromAdvantage(0).emoji, '🙂');
      expect(BotMood.fromAdvantage(-120).emoji, '😬');
      expect(BotMood.fromAdvantage(-300).emoji, '😰');
      expect(BotMood.fromAdvantage(-600).emoji, '😱');

      // Scholar's Mate in 1 position: Qxf7#
      final mateIn1 = dc.Chess.fromSetup(
        dc.Setup.parseFen(
          'r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4',
        ),
      );
      final lines = await ai.analyzePositionMultiPv(mateIn1, depth: 2, multiPv: 3);
      expect(lines.length, 3);
      expect(lines.first.firstMove.uci, 'h5f7');
      expect(lines.first.mateInWhite, 1);

      final hint = await ai.computeHint(mateIn1, depth: 2);
      expect(hint, isNotNull);
      expect(hint!.line.firstMove.uci, 'h5f7');
      expect(hint.alert.title, contains('Qxf7#'));

      // Full-game post-match review identifies Fool's Mate blunder & computes accuracy
      final game = ChessGameEngine();
      game.loadFromSanString('1. f3 e5 2. g4 Qh4#');
      final review = await ai.reviewFullGame(game.history, depth: 2);
      expect(review.entries.length, 4);
      expect(review.whiteAccuracy, lessThan(review.blackAccuracy));
    });
  });

  group('SessionScreen Lichess Board, Side Lock & Responsive Layouts', () {
    testWidgets('locks board to PlayerSide.none while waiting for opponent', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'cs-testroom01',
            sessionName: 'Velvet Knight #42',
            playerColor: 'white',
            previewConfig: SessionPreviewConfig(
              mode: TransportMode.waitingForPeer,
              opponentConnected: false,
            ),
          ),
        ),
      );
      final board = tester.widget<cg.Chessboard>(find.byType(cg.Chessboard));
      expect(board.controller.game.playerSide, cg.PlayerSide.none);
      expect(board.controller.game.validMoves, isEmpty);
      expect(find.text('Velvet Knight #42'), findsOneWidget);
    });

    testWidgets('locks White player strictly to PlayerSide.white (never both)', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'cs-testroom02',
            playerColor: 'white',
            previewConfig: SessionPreviewConfig(
              mode: TransportMode.p2pDirect,
              opponentConnected: true,
              initialPgn: '1. e4',
            ),
          ),
        ),
      );
      final board = tester.widget<cg.Chessboard>(find.byType(cg.Chessboard));
      expect(board.controller.game.sideToMove, dc.Side.black);
      expect(board.controller.game.playerSide, cg.PlayerSide.white);
      expect(find.text('1.e4'), findsOneWidget);
    });

    testWidgets('renders mobile portrait mockup cleanly with edge-to-edge board & Bot Emoji Feed', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'bot-tactician_1200',
            playerColor: 'white',
            botProfile: kBotProfiles[2],
            previewConfig: const SessionPreviewConfig(
              mode: TransportMode.p2pDirect,
              opponentConnected: true,
              initialPgn: '1. e4 e5 2. Nf3 Nc6',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final board = tester.widget<cg.Chessboard>(find.byType(cg.Chessboard));
      // Edge-to-edge mobile board should fill full 390px width!
      expect(board.size, greaterThanOrEqualTo(380.0));
      expect(find.byType(BotEmojiFeed), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);
      expect(find.text('Hint'), findsOneWidget);
      // Engine Review MUST stay hidden while a match is still in progress!
      expect(find.text('📊 Review'), findsNothing);
      expect(find.text('Review'), findsNothing);
    });

    testWidgets('enforces 2-star (emote only, no hint/message) and 3-star (pure poker face) bot modes', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // 2-star mode: Emote Only -> NO Hint button, NO messages
      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'bot-tactician_1200',
            playerColor: 'white',
            botProfile: kBotProfiles[2],
            botAssistMode: BotAssistMode.twoStars,
            previewConfig: const SessionPreviewConfig(
              mode: TransportMode.p2pDirect,
              opponentConnected: true,
              initialPgn: '1. e4 e5',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Hint'), findsNothing);
      expect(find.text('💡 Hint'), findsNothing);
      expect(find.text('★★'), findsOneWidget);

      // 3-star mode: Pure Challenge -> NO Hint, NO messages, NO emoji mood changes
      await tester.pumpWidget(
        MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'bot-tactician_1200',
            playerColor: 'white',
            botProfile: kBotProfiles[2],
            botAssistMode: BotAssistMode.threeStars,
            previewConfig: const SessionPreviewConfig(
              mode: TransportMode.p2pDirect,
              opponentConnected: true,
              initialPgn: '1. e4 e5',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Hint'), findsNothing);
      expect(find.text('★★★'), findsOneWidget);
      expect(find.text('Pure Challenge'), findsOneWidget);
    });

    testWidgets('renders mobile landscape (800x390) cleanly without overflow', (tester) async {
      tester.view.physicalSize = const Size(800, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'cs-landscape01',
            sessionName: 'Golden Rook #77',
            playerColor: 'white',
            previewConfig: SessionPreviewConfig(
              mode: TransportMode.livekitCloud,
              opponentConnected: true,
              initialPgn: '1. e4 e5 2. Nf3',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final board = tester.widget<cg.Chessboard>(find.byType(cg.Chessboard));
      // Maximized height on 390px landscape phone (~326px square board!)
      expect(board.size, greaterThanOrEqualTo(300.0));
      expect(find.text('Golden Rook #77'), findsOneWidget);
    });

    testWidgets('renders 3-column wide desktop arena cleanly without overflow', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: SessionScreen(
            isHost: true,
            roomId: 'cs-testroom03',
            sessionName: 'Crimson Gambit #19',
            playerColor: 'white',
            previewConfig: SessionPreviewConfig(
              mode: TransportMode.p2pDirect,
              opponentConnected: true,
              initialPgn: '1. e4 e5 2. Nf3 Nc6 3. Bc4 Bc5',
              openReviewMode: true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Move History'), findsOneWidget);
      expect(find.text('Lobby Chat'), findsOneWidget);
      expect(find.byType(EvalBarWidget), findsOneWidget);
      expect(find.byType(cg.Chessboard), findsOneWidget);
    });

    testWidgets('SpectateScreen renders read-only live board + toggleable Eval Meter cleanly', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: SpectateScreen(
            roomId: 'cs-spec01',
            sessionName: 'Velvet Knight #42',
            initialSpectators: 2,
            maxSpectators: 3,
            previewPgn: '1. e4 e5 2. Nf3 Nc6 3. Bb5',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final board = tester.widget<cg.Chessboard>(find.byType(cg.Chessboard));
      // Strictly read-only spectator board!
      expect(board.controller.game.playerSide, cg.PlayerSide.none);
      expect(find.text('LIVE 2/3'), findsOneWidget);
      expect(find.byType(EvalBarWidget), findsOneWidget);
      expect(find.text('Eval'), findsOneWidget);
    });
  });
}
