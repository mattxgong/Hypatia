import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;

const _inlineTag = 'math-inline';
const _blockTag = 'math-block';

/// GitHub-flavored markdown plus TeX math: `\(..\)` / `$..$` inline and
/// `\[..\]` / `$$..$$` display.
final mathExtensionSet = md.ExtensionSet(
  [MathBlockSyntax(), ...md.ExtensionSet.gitHubFlavored.blockSyntaxes],
  [MathInlineSyntax(), ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes],
);

final mathBuilders = <String, MarkdownElementBuilder>{
  _inlineTag: _MathBuilder(block: false),
  _blockTag: _MathBuilder(block: true),
};

class MathInlineSyntax extends md.InlineSyntax {
  MathInlineSyntax()
    : super(
        r'\$\$([\s\S]+?)\$\$'
        r'|\\\(([\s\S]+?)\\\)'
        r'|\\\[([\s\S]+?)\\\]'
        // A lone `$` pair must hug its content, so prices like "$5 or $10" stay text.
        r'|(?<![\\\w$])\$(?=\S)([^$\n]+?)(?<=\S)\$(?![\w$])',
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final display = match[1] ?? match[3];
    final tex = display ?? match[2] ?? match[4]!;
    final element = md.Element.text(_inlineTag, tex);
    if (display != null) element.attributes['display'] = 'true';
    parser.addNode(element);
    return true;
  }
}

/// Inline math (`\(..\)` or `$..$`) that makes up a whole line, with an
/// optional closing punctuation mark: it stands on its own, so it is displayed.
final standaloneInlineMath = RegExp(
  r'^ {0,3}(?:\\\(((?:(?!\\\)).)+)\\\)|\$([^$]+)\$)[ \t]*([.,;:])?[ \t]*$',
);

/// A `$$` or `\[` line opens display math that runs until the matching closer.
/// A line that is nothing but inline math is display math too.
class MathBlockSyntax extends md.BlockSyntax {
  static final _open = RegExp(r'^ {0,3}(\$\$|\\\[)(.*)$');

  @override
  RegExp get pattern => _open;

  @override
  bool canParse(md.BlockParser parser) {
    if (standaloneInlineMath.hasMatch(parser.current.content)) return true;
    final match = _open.firstMatch(parser.current.content);
    if (match == null) return false;
    final close = _closerFor(match[1]!);
    final end = match[2]!.indexOf(close);
    // `$$x$$ and more` on one line is inline math inside a paragraph.
    return end < 0 || match[2]!.substring(end + close.length).trim().isEmpty;
  }

  @override
  md.Node parse(md.BlockParser parser) {
    final alone = standaloneInlineMath.firstMatch(parser.current.content);
    if (alone != null) {
      parser.advance();
      final tex = (alone[1] ?? alone[2]!).trim();
      return md.Element.text(_blockTag, '$tex${alone[3] ?? ''}');
    }
    final match = _open.firstMatch(parser.current.content)!;
    final close = _closerFor(match[1]!);
    final rest = match[2]!;
    final lines = <String>[];
    parser.advance();

    final end = rest.indexOf(close);
    if (end >= 0) {
      lines.add(rest.substring(0, end));
    } else {
      lines.add(rest);
      while (!parser.isDone) {
        final line = parser.current.content;
        parser.advance();
        final i = line.indexOf(close);
        if (i >= 0) {
          lines.add(line.substring(0, i));
          break;
        }
        lines.add(line);
      }
    }
    return md.Element.text(_blockTag, lines.join('\n').trim());
  }

  static String _closerFor(String opener) => opener == r'$$' ? r'$$' : r'\]';
}

class _MathBuilder extends MarkdownElementBuilder {
  _MathBuilder({required this.block});

  final bool block;

  @override
  bool isBlockElement() => block;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final tex = element.textContent.trim();
    if (tex.isEmpty) return null;
    final display = block || element.attributes['display'] == 'true';
    final style = parentStyle ?? DefaultTextStyle.of(context).style;
    final math = Math.tex(
      tex,
      mathStyle: display ? MathStyle.display : MathStyle.text,
      textStyle: style,
      onErrorFallback: (_) => Text(display ? '\\[$tex\\]' : '\\($tex\\)'),
    );

    if (block) {
      // Centered like typeset display math; scrolls when wider than the page.
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: constraints.hasBoundedWidth
                    ? constraints.maxWidth
                    : 0,
              ),
              child: Center(child: math),
            ),
          ),
        ),
      );
    }
    // A Text wrapper lets the markdown builder merge the math into the
    // surrounding paragraph instead of breaking the line around it. Split
    // where TeX would break a line (after top-level relations and operators),
    // each part is its own span, so a long formula wraps like words do.
    final padding = EdgeInsets.symmetric(vertical: _halfLeading(style));
    return Text.rich(
      TextSpan(
        children: [
          for (final part in display ? [math] : math.texBreak().parts)
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              // Tall math (fractions) grows its line; this keeps a text-like
              // gap to neighbouring lines.
              child: Padding(
                padding: padding,
                child: _ShrinkToLine(child: part),
              ),
            ),
        ],
      ),
    );
  }

  static double _halfLeading(TextStyle style) {
    final fontSize = style.fontSize ?? 14;
    return fontSize * ((style.height ?? 1.2) - 1).clamp(0.25, 1.0) / 2;
  }
}

/// Scales its child down, keeping its baseline, when it's wider than the
/// line: a part of a formula with no break point in it (one long product,
/// say) on a phone. A horizontal scroll would lose the baseline that keeps
/// inline math level with the words around it.
class _ShrinkToLine extends SingleChildRenderObjectWidget {
  const _ShrinkToLine({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderShrinkToLine();
}

class _RenderShrinkToLine extends RenderProxyBox {
  double _scale = 1;

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(
      BoxConstraints(maxHeight: constraints.maxHeight),
      parentUsesSize: true,
    );
    final width = child.size.width;
    _scale = constraints.hasBoundedWidth && width > constraints.maxWidth
        ? constraints.maxWidth / width
        : 1;
    size = constraints.constrain(child.size * _scale);
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final distance = child!.getDistanceToActualBaseline(baseline);
    return distance == null ? null : distance * _scale;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final natural = child!.getDryLayout(
      BoxConstraints(maxHeight: constraints.maxHeight),
    );
    final scale =
        constraints.hasBoundedWidth && natural.width > constraints.maxWidth
        ? constraints.maxWidth / natural.width
        : 1.0;
    return constraints.constrain(natural * scale);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1) return super.paint(context, offset);
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.diagonal3Values(_scale, _scale, 1),
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer? : null,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(
        transform: Matrix4.diagonal3Values(_scale, _scale, 1),
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.scaleByDouble(_scale, _scale, 1, 1);
  }
}
