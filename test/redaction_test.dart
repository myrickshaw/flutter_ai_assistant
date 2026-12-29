import 'dart:ui';

import 'package:flutter_ai_assistant/flutter_ai_assistant.dart';
import 'package:flutter_ai_assistant/src/context/screen_context.dart';
import 'package:flutter_ai_assistant/src/llm/conversation_memory.dart';
import 'package:flutter_ai_assistant/src/llm/react_agent.dart';
import 'package:flutter_ai_assistant/src/models/app_context_snapshot.dart';
import 'package:flutter_ai_assistant/src/models/ui_element.dart';
import 'package:flutter_ai_assistant/src/tools/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

const _secret = 'SECRET';
const _masked = '<redacted>';

String _mask(String text) => text.replaceAll(_secret, _masked);

class _Request {
  final String? systemPrompt;
  final List<LlmMessage> messages;

  _Request(this.systemPrompt, this.messages);

  Iterable<String> get texts sync* {
    if (systemPrompt != null) yield systemPrompt!;
    for (final message in messages) {
      if (message.content != null) yield message.content!;
    }
  }
}

class _ScriptedProvider extends LlmProvider {
  final List<LlmResponse> _script;
  final List<_Request> requests = [];

  _ScriptedProvider(this._script);

  @override
  Future<LlmResponse> sendMessage({
    required List<LlmMessage> messages,
    required List<ToolDefinition> tools,
    String? systemPrompt,
  }) async {
    requests.add(_Request(systemPrompt, List.of(messages)));
    return _script[requests.length - 1];
  }
}

ToolCall _call(String id, String name, [Map<String, dynamic>? args]) =>
    ToolCall(id: id, name: name, arguments: args ?? const {});

AppContextSnapshot _snapshot() => AppContextSnapshot(
  currentRoute: '/trip/$_secret',
  navigationStack: const ['/home', '/trip/$_secret'],
  screenContext: ScreenContext(
    elements: const [
      UiElement(
        nodeId: 1,
        label: 'Driver phone $_secret',
        value: 'value $_secret',
        type: UiElementType.text,
        availableActions: [],
        parentLabels: ['card $_secret'],
        bounds: Rect.zero,
      ),
      UiElement(
        nodeId: 2,
        label: 'Section $_secret',
        type: UiElementType.header,
        availableActions: [],
        bounds: Rect.zero,
      ),
    ],
    capturedAt: DateTime(2026),
  ),
  globalState: const {'pickup': 'pickup $_secret'},
);

ToolRegistry _tools() => ToolRegistry()
  ..register(
    AiTool(
      name: 'read_trip',
      description: 'Returns trip data.',
      handler: (_) async => {'driver': 'driver $_secret'},
    ),
  )
  ..register(
    AiTool(
      name: 'broken',
      description: 'Always fails.',
      handler: (_) async => throw Exception('no element "$_secret"'),
    ),
  )
  ..register(
    AiTool(
      name: 'ask_user',
      description: 'Asks the user.',
      handler: (_) async => {'userResponse': 'answer $_secret'},
    ),
  );

ReactAgent _agent(
  _ScriptedProvider provider, {
  AiRedactor? redactor = _mask,
  bool redactUserMessages = false,
  String? appPurpose,
}) => ReactAgent(
  provider: provider,
  toolRegistry: _tools(),
  memory: ConversationMemory(maxMessages: 60),
  maxVerificationAttempts: 1,
  redactor: redactor,
  redactUserMessages: redactUserMessages,
  appPurpose: appPurpose,
);

List<LlmResponse> _toolsThenDone(List<ToolCall> calls) => [
  LlmResponse(toolCalls: calls),
  const LlmResponse(textContent: 'Done.'),
  const LlmResponse(textContent: 'Done.'),
];

Future<_ScriptedProvider> _run({
  required List<ToolCall> calls,
  String userMessage = 'show my trip',
  AiRedactor? redactor = _mask,
  bool redactUserMessages = false,
  String? appPurpose,
}) async {
  final provider = _ScriptedProvider(_toolsThenDone(calls));
  await _agent(
    provider,
    redactor: redactor,
    redactUserMessages: redactUserMessages,
    appPurpose: appPurpose,
  ).run(userMessage: userMessage, contextBuilder: () async => _snapshot());
  return provider;
}

String _toolResult(_ScriptedProvider provider, String callId) => provider
    .requests
    .last
    .messages
    .firstWhere((m) => m.role == LlmRole.tool && m.toolCallId == callId)
    .content!;

void main() {
  group('redactor', () {
    test(
      'runs on the screen, app state, route, tool results and the final check',
      () async {
        final provider = await _run(
          calls: [_call('t1', 'read_trip'), _call('t2', 'broken')],
        );

        expect(provider.requests, hasLength(3));
        for (final request in provider.requests) {
          for (final text in request.texts) {
            expect(text, isNot(contains(_secret)));
          }
        }

        final systemPrompt = provider.requests.first.systemPrompt!;
        expect(systemPrompt, contains('Driver phone $_masked'));
        expect(systemPrompt, contains('value $_masked'));
        expect(systemPrompt, contains('card $_masked'));
        expect(systemPrompt, contains('--- Section $_masked ---'));
        expect(systemPrompt, contains('pickup: pickup $_masked'));
        expect(systemPrompt, contains('CURRENT SCREEN: /trip/$_masked'));
        expect(systemPrompt, contains('/home → /trip/$_masked'));

        expect(_toolResult(provider, 't1'), contains('driver $_masked'));
        expect(_toolResult(provider, 't2'), contains('no element "$_masked"'));

        final finalCheck = provider.requests.last.messages.lastWhere(
          (m) => m.role == LlmRole.user,
        );
        expect(finalCheck.content, contains('[SYSTEM — FINAL CHECK]'));
        expect(finalCheck.content, contains('Driver phone $_masked'));
      },
    );

    test('without a redactor the agent sends app text unchanged', () async {
      final provider = await _run(
        calls: [_call('t1', 'read_trip')],
        redactor: null,
      );

      expect(
        provider.requests.first.systemPrompt,
        contains('Driver phone $_secret'),
      );
      expect(_toolResult(provider, 't1'), contains('driver $_secret'));
    });

    test('leaves the user\'s messages alone by default', () async {
      final provider = await _run(
        calls: [_call('t1', 'ask_user')],
        userMessage: 'call $_secret',
      );

      final messages = provider.requests.last.messages;
      expect(messages.first.content, 'call $_secret');
      expect(_toolResult(provider, 't1'), contains('answer $_secret'));
      expect(
        messages.last.content,
        contains('The user asked: "call $_secret"'),
      );
    });

    test('masks the user\'s messages when redactUserMessages is on', () async {
      final provider = await _run(
        calls: [_call('t1', 'ask_user')],
        userMessage: 'call $_secret',
        redactUserMessages: true,
      );

      for (final request in provider.requests) {
        for (final text in request.texts) {
          expect(text, isNot(contains(_secret)));
        }
      }
      final messages = provider.requests.last.messages;
      expect(messages.first.content, 'call $_masked');
      expect(_toolResult(provider, 't1'), contains('answer $_masked'));
    });

    test('sends the developer-written prompt parts as written', () async {
      final provider = await _run(
        calls: [_call('t1', 'read_trip')],
        appPurpose: 'Purpose $_secret',
      );

      expect(
        provider.requests.first.systemPrompt,
        contains('APP PURPOSE: Purpose $_secret'),
      );
    });
  });
}
