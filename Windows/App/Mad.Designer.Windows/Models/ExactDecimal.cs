//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

using System.Globalization;
using System.Numerics;

namespace Mad.Designer.Windows.Models;

/// <summary>An exact decimal value carried by the engine's exact transport
/// (<c>mad.report/2</c> and exact <c>node-result</c>).  The canonical invariant
/// string and scale are preserved for display and export without passing through
/// <see cref="double"/> or <see cref="decimal"/>: the latter has only 28–29
/// significant digits and silently rounds a 38-digit value.  Comparison is exact
/// numeric comparison so the grid still sorts numerically.</summary>
public sealed class ExactDecimal : IComparable, IComparable<ExactDecimal>, IEquatable<ExactDecimal>, IFormattable
{
    private const int MaximumExponentMagnitude = 400;

    private readonly string _text;
    private readonly bool _negative;
    private readonly BigInteger _digits;
    private readonly int _scale;

    private ExactDecimal(string text, bool negative, BigInteger digits, int scale)
    {
        _text = text;
        _negative = negative && !digits.IsZero;
        _digits = digits;
        _scale = scale;
    }

    /// <summary>The canonical text as the engine sent it, including its scale.</summary>
    public string Text => _text;

    /// <summary>Parses an invariant decimal token.  Accepts an optional sign, an
    /// optional fractional part and an optional base-10 exponent; rejects anything
    /// else (including whitespace, grouping separators and non-finite spellings).</summary>
    public static ExactDecimal Parse(string text)
    {
        if (string.IsNullOrEmpty(text)) throw new FormatException("An exact decimal requires digits.");
        if (text.Length > 8192) throw new FormatException("The exact decimal token is too long.");
        int i = 0;
        bool negative = false;
        if (text[i] == '+' || text[i] == '-')
        {
            negative = text[i] == '-';
            i++;
        }
        int integerStart = i;
        while (i < text.Length && char.IsAsciiDigit(text[i])) i++;
        int integerDigits = i - integerStart;
        int fractionDigits = 0;
        int fractionStart = i;
        if (i < text.Length && text[i] == '.')
        {
            i++;
            int start = i;
            while (i < text.Length && char.IsAsciiDigit(text[i])) i++;
            fractionDigits = i - start;
            if (fractionDigits == 0) throw new FormatException("The decimal fraction has no digits.");
            fractionStart = start;
        }
        if (integerDigits == 0 && fractionDigits == 0)
            throw new FormatException("An exact decimal requires digits.");
        int exponent = 0;
        if (i < text.Length && (text[i] == 'e' || text[i] == 'E'))
        {
            i++;
            bool exponentNegative = false;
            if (i < text.Length && (text[i] == '+' || text[i] == '-'))
            {
                exponentNegative = text[i] == '-';
                i++;
            }
            int exponentStart = i;
            while (i < text.Length && char.IsAsciiDigit(text[i])) i++;
            if (i == exponentStart) throw new FormatException("The decimal exponent has no digits.");
            if (!int.TryParse(text.AsSpan(exponentStart, i - exponentStart), NumberStyles.None,
                    CultureInfo.InvariantCulture, out exponent) ||
                exponent > MaximumExponentMagnitude)
                throw new FormatException("The decimal exponent is outside the supported range.");
            if (exponentNegative) exponent = -exponent;
        }
        if (i != text.Length) throw new FormatException("The exact decimal token contains invalid characters.");

        int totalDigits = integerDigits + fractionDigits;
        if (totalDigits > 4096) throw new FormatException("The exact decimal has too many digits.");
        BigInteger digits;
        if (totalDigits <= 512)
        {
            Span<char> digitBuffer = stackalloc char[totalDigits];
            int count = 0;
            for (int k = integerStart; k < integerStart + integerDigits; k++) digitBuffer[count++] = text[k];
            for (int k = fractionStart; k < fractionStart + fractionDigits; k++) digitBuffer[count++] = text[k];
            digits = count == 0
                ? BigInteger.Zero
                : BigInteger.Parse(new string(digitBuffer), NumberStyles.None, CultureInfo.InvariantCulture);
        }
        else
        {
            char[] digitBuffer = new char[totalDigits];
            int count = 0;
            for (int k = integerStart; k < integerStart + integerDigits; k++) digitBuffer[count++] = text[k];
            for (int k = fractionStart; k < fractionStart + fractionDigits; k++) digitBuffer[count++] = text[k];
            digits = count == 0
                ? BigInteger.Zero
                : BigInteger.Parse(new string(digitBuffer, 0, count), NumberStyles.None, CultureInfo.InvariantCulture);
        }
        int scale = fractionDigits - exponent;
        if (Math.Abs(scale) > MaximumExponentMagnitude)
            throw new FormatException("The decimal scale is outside the supported range.");
        return new ExactDecimal(text, negative, digits, scale);
    }

    public int CompareTo(ExactDecimal? other)
    {
        if (other is null) return 1;
        int signA = _digits.IsZero ? 0 : (_negative ? -1 : 1);
        int signB = other._digits.IsZero ? 0 : (other._negative ? -1 : 1);
        if (signA != signB) return signA < signB ? -1 : 1;
        if (signA == 0) return 0;
        int scale = Math.Max(_scale, other._scale);
        BigInteger a = _digits * BigInteger.Pow(10, scale - _scale);
        BigInteger b = other._digits * BigInteger.Pow(10, scale - other._scale);
        int magnitude = a.CompareTo(b);
        return signA < 0 ? -magnitude : magnitude;
    }

    public int CompareTo(object? obj)
    {
        if (obj is null) return 1;
        if (obj is ExactDecimal other) return CompareTo(other);
        throw new ArgumentException("Object is not an ExactDecimal.", nameof(obj));
    }

    public bool Equals(ExactDecimal? other) => other is not null && CompareTo(other) == 0;

    public override bool Equals(object? obj) => obj is ExactDecimal other && Equals(other);

    public override int GetHashCode()
    {
        // Hash the numeric value: normalize away trailing fractional zeros.
        BigInteger digits = _digits;
        int scale = _scale;
        if (digits.IsZero) return 0;
        while (scale > 0 && (digits % 10).IsZero)
        {
            digits /= 10;
            scale--;
        }
        return HashCode.Combine(_negative, digits, scale);
    }

    public string ToString(string? format, IFormatProvider? formatProvider) => _text;

    public override string ToString() => _text;
}
