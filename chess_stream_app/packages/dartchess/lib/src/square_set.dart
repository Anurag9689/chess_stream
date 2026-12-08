import 'package:meta/meta.dart';
import './models.dart';

/// A finite set of all squares on a chessboard.
///
/// Represented as two unsigned 32-bit integers ([lo] for squares 0..31 and
/// [hi] for squares 32..63) so all 64-bit bitboard operations execute with
/// exact precision across Native (Android/iOS/Desktop), WebAssembly, AND
/// JavaScript (`dart2js`).
@immutable
class SquareSet {
  final int lo;
  final int hi;

  /// Creates a [SquareSet] from unsigned 32-bit [lo] (bits 0..31) and [hi] (bits 32..63).
  const SquareSet.fromLoHi(int lo, int hi)
    : lo = lo & 0xFFFFFFFF,
      hi = hi & 0xFFFFFFFF;

  /// Creates a [SquareSet] from a 32-bit-safe integer value (bits 0..31).
  const SquareSet(int value)
    : lo = value & 0xFFFFFFFF,
      hi = 0;

  /// Creates a [SquareSet] with a single [Square].
  const SquareSet.fromSquare(Square square)
    : lo = square < 32 ? ((1 << square) & 0xFFFFFFFF) : 0,
      hi = square >= 32 ? ((1 << (square - 32)) & 0xFFFFFFFF) : 0;

  /// Creates a [SquareSet] from several [Square]s.
  factory SquareSet.fromSquares(Iterable<Square> squares) {
    int lo = 0;
    int hi = 0;
    for (final square in squares) {
      if (square < 32) {
        lo = (lo | (1 << square)) & 0xFFFFFFFF;
      } else {
        hi = (hi | (1 << (square - 32))) & 0xFFFFFFFF;
      }
    }
    return SquareSet.fromLoHi(lo, hi);
  }

  /// Create a [SquareSet] containing all squares of the given rank.
  const SquareSet.fromRank(Rank rank)
    : assert(rank >= 0 && rank < 8),
      lo = rank < 4 ? ((0xFF << (8 * rank)) & 0xFFFFFFFF) : 0,
      hi = rank >= 4 ? ((0xFF << (8 * (rank - 4))) & 0xFFFFFFFF) : 0;

  /// Create a [SquareSet] containing all squares of the given file.
  const SquareSet.fromFile(File file)
    : assert(file >= 0 && file < 8),
      lo = (0x01010101 << file) & 0xFFFFFFFF,
      hi = (0x01010101 << file) & 0xFFFFFFFF;

  /// Create a [SquareSet] containing all squares of the given backrank [Side].
  const SquareSet.backrankOf(Side side)
    : lo = side == Side.white ? 0x000000FF : 0x00000000,
      hi = side == Side.white ? 0x00000000 : 0xFF000000;

  static const empty = SquareSet.fromLoHi(0x00000000, 0x00000000);
  static const full = SquareSet.fromLoHi(0xFFFFFFFF, 0xFFFFFFFF);
  static const lightSquares = SquareSet.fromLoHi(0x55AA55AA, 0x55AA55AA);
  static const darkSquares = SquareSet.fromLoHi(0xAA55AA55, 0xAA55AA55);
  static const diagonal = SquareSet.fromLoHi(0x08040201, 0x80402010);
  static const antidiagonal = SquareSet.fromLoHi(0x10204080, 0x01020408);
  static const corners = SquareSet.fromLoHi(0x00000081, 0x81000000);
  static const center = SquareSet.fromLoHi(0x18000000, 0x00000018);
  static const backranks = SquareSet.fromLoHi(0x000000FF, 0xFF000000);
  static const firstRank = SquareSet.fromLoHi(0x000000FF, 0x00000000);
  static const eighthRank = SquareSet.fromLoHi(0x00000000, 0xFF000000);
  static const aFile = SquareSet.fromLoHi(0x01010101, 0x01010101);
  static const hFile = SquareSet.fromLoHi(0x80808080, 0x80808080);

  /// Bitwise right shift
  SquareSet shr(int shift) {
    if (shift >= 64) return SquareSet.empty;
    if (shift <= 0) return this;
    if (shift >= 32) {
      return SquareSet.fromLoHi((hi >>> (shift - 32)) & 0xFFFFFFFF, 0);
    }
    return SquareSet.fromLoHi(
      ((lo >>> shift) | (hi << (32 - shift))) & 0xFFFFFFFF,
      (hi >>> shift) & 0xFFFFFFFF,
    );
  }

  /// Bitwise left shift
  SquareSet shl(int shift) {
    if (shift >= 64) return SquareSet.empty;
    if (shift <= 0) return this;
    if (shift >= 32) {
      return SquareSet.fromLoHi(0, (lo << (shift - 32)) & 0xFFFFFFFF);
    }
    return SquareSet.fromLoHi(
      (lo << shift) & 0xFFFFFFFF,
      ((hi << shift) | (lo >>> (32 - shift))) & 0xFFFFFFFF,
    );
  }

  /// Returns a new [SquareSet] with a bitwise XOR of this set and [other].
  SquareSet xor(SquareSet other) => SquareSet.fromLoHi(lo ^ other.lo, hi ^ other.hi);
  SquareSet operator ^(SquareSet other) => SquareSet.fromLoHi(lo ^ other.lo, hi ^ other.hi);

  /// Returns a new [SquareSet] with the squares that are in either this set or [other].
  SquareSet union(SquareSet other) => SquareSet.fromLoHi(lo | other.lo, hi | other.hi);
  SquareSet operator |(SquareSet other) => SquareSet.fromLoHi(lo | other.lo, hi | other.hi);

  /// Returns a new [SquareSet] with the squares that are in both this set and [other].
  SquareSet intersect(SquareSet other) => SquareSet.fromLoHi(lo & other.lo, hi & other.hi);
  SquareSet operator &(SquareSet other) => SquareSet.fromLoHi(lo & other.lo, hi & other.hi);

  /// 64-bit unsigned subtraction (used by Hyperbola Quintessence sliding attack computation).
  SquareSet minus(SquareSet other) {
    final borrow = lo < other.lo ? 1 : 0;
    return SquareSet.fromLoHi(
      (lo - other.lo) & 0xFFFFFFFF,
      (hi - other.hi - borrow) & 0xFFFFFFFF,
    );
  }

  SquareSet operator -(SquareSet other) => minus(other);

  /// Returns the set complement of this set.
  SquareSet complement() => SquareSet.fromLoHi(~lo, ~hi);

  /// Returns the set difference of this set and [other].
  SquareSet diff(SquareSet other) => SquareSet.fromLoHi(lo & ~other.lo, hi & ~other.hi);

  /// Flips the set vertically (reverses rank order).
  SquareSet flipVertical() => SquareSet.fromLoHi(_swapBytes32(hi), _swapBytes32(lo));

  /// Flips the set horizontally (reverses file order within each rank).
  SquareSet mirrorHorizontal() => SquareSet.fromLoHi(_mirrorBytes32(lo), _mirrorBytes32(hi));

  /// Returns the number of squares in the set.
  int get size => _popcnt32(lo) + _popcnt32(hi);

  /// Returns true if the set is empty.
  bool get isEmpty => lo == 0 && hi == 0;

  /// Returns true if the set is not empty.
  bool get isNotEmpty => lo != 0 || hi != 0;

  /// Returns the first square in the set, or null if the set is empty.
  Square? get first {
    if (lo != 0) return Square(_ctz32(lo));
    if (hi != 0) return Square(32 + _ctz32(hi));
    return null;
  }

  /// Returns the last square in the set, or null if the set is empty.
  Square? get last {
    if (hi != 0) return Square(63 - _clz32(hi));
    if (lo != 0) return Square(31 - _clz32(lo));
    return null;
  }

  /// Returns the squares in the set as an iterable.
  Iterable<Square> get squares => _iterateSquares();

  /// Returns the squares in the set as an iterable in reverse order.
  Iterable<Square> get squaresReversed => _iterateSquaresReversed();

  /// Returns true if the set contains more than one square.
  bool get moreThanOne => isNotEmpty && size > 1;

  /// Returns square if it is single, otherwise returns null.
  Square? get singleSquare => moreThanOne ? null : last;

  /// Returns true if the [SquareSet] contains the given [square].
  bool has(Square square) {
    if (square < 32) {
      return (lo & ((1 << square) & 0xFFFFFFFF)) != 0;
    }
    return (hi & ((1 << (square - 32)) & 0xFFFFFFFF)) != 0;
  }

  /// Returns true if the square set has any square in the [other] square set.
  bool isIntersected(SquareSet other) => intersect(other).isNotEmpty;

  /// Returns true if the square set is disjoint from the [other] square set.
  bool isDisjoint(SquareSet other) => intersect(other).isEmpty;

  /// Returns a new [SquareSet] with the given [square] added.
  SquareSet withSquare(Square square) {
    if (square < 32) {
      return SquareSet.fromLoHi(lo | (1 << square), hi);
    }
    return SquareSet.fromLoHi(lo, hi | (1 << (square - 32)));
  }

  /// Returns a new [SquareSet] with the given [square] removed.
  SquareSet withoutSquare(Square square) {
    if (square < 32) {
      return SquareSet.fromLoHi(lo & ~(1 << square), hi);
    }
    return SquareSet.fromLoHi(lo, hi & ~(1 << (square - 32)));
  }

  /// Removes [Square] if present, or put it if absent.
  SquareSet toggleSquare(Square square) {
    if (square < 32) {
      return SquareSet.fromLoHi(lo ^ (1 << square), hi);
    }
    return SquareSet.fromLoHi(lo, hi ^ (1 << (square - 32)));
  }

  /// Returns a new [SquareSet] with its first [Square] removed.
  SquareSet withoutFirst() {
    final f = first;
    return f != null ? withoutSquare(f) : empty;
  }

  /// Returns the hexadecimal string representation of the bitboard value.
  String toHexString() {
    if (isEmpty) return '0';
    final h = hi.toRadixString(16).toUpperCase().padLeft(8, '0');
    final l = lo.toRadixString(16).toUpperCase().padLeft(8, '0');
    return '0x$h$l';
  }

  Iterable<Square> _iterateSquares() sync* {
    int l = lo;
    while (l != 0) {
      final bit = _ctz32(l);
      l = (l & (l - 1)) & 0xFFFFFFFF;
      yield Square(bit);
    }
    int h = hi;
    while (h != 0) {
      final bit = _ctz32(h);
      h = (h & (h - 1)) & 0xFFFFFFFF;
      yield Square(32 + bit);
    }
  }

  Iterable<Square> _iterateSquaresReversed() sync* {
    int h = hi;
    while (h != 0) {
      final bit = 31 - _clz32(h);
      h = (h ^ ((1 << bit) & 0xFFFFFFFF)) & 0xFFFFFFFF;
      yield Square(32 + bit);
    }
    int l = lo;
    while (l != 0) {
      final bit = 31 - _clz32(l);
      l = (l ^ ((1 << bit) & 0xFFFFFFFF)) & 0xFFFFFFFF;
      yield Square(bit);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SquareSet && other.lo == lo && other.hi == hi;

  @override
  int get hashCode => Object.hash(lo, hi);

  @override
  String toString() => 'SquareSet(${toHexString()})';
}

int _swapBytes32(int x) {
  final u = x & 0xFFFFFFFF;
  return (((u & 0x000000FF) << 24) |
          ((u & 0x0000FF00) << 8) |
          ((u >>> 8) & 0x0000FF00) |
          ((u >>> 24) & 0x000000FF)) &
      0xFFFFFFFF;
}

int _mirrorBytes32(int x) {
  int r = x & 0xFFFFFFFF;
  r = (((r >>> 1) & 0x55555555) | ((r & 0x55555555) << 1)) & 0xFFFFFFFF;
  r = (((r >>> 2) & 0x33333333) | ((r & 0x33333333) << 2)) & 0xFFFFFFFF;
  r = (((r >>> 4) & 0x0F0F0F0F) | ((r & 0x0F0F0F0F) << 4)) & 0xFFFFFFFF;
  return r;
}

int _popcnt32(int x) {
  int n = x & 0xFFFFFFFF;
  n = n - ((n >>> 1) & 0x55555555);
  n = (n & 0x33333333) + ((n >>> 2) & 0x33333333);
  n = (n + (n >>> 4)) & 0x0F0F0F0F;
  n = n + (n >>> 8);
  n = n + (n >>> 16);
  return n & 0x3F;
}

int _ctz32(int x) {
  final u = x & 0xFFFFFFFF;
  final lsb = (u & (-u)) & 0xFFFFFFFF;
  return _popcnt32((lsb - 1) & 0xFFFFFFFF);
}

int _clz32(int x) {
  int r = x & 0xFFFFFFFF;
  r |= r >>> 1;
  r |= r >>> 2;
  r |= r >>> 4;
  r |= r >>> 8;
  r |= r >>> 16;
  return 32 - _popcnt32(r);
}
