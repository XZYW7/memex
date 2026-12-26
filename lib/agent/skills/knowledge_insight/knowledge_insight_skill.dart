import 'dart:convert';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:memex/agent/prompts.dart';
import 'package:memex/agent/run_mode/agent_action_approval_service.dart';
import 'package:memex/agent/skills/knowledge_insight/native_widgets.dart';

import 'package:memex/data/model/chat_artifact.dart';
import 'package:memex/data/services/event_bus_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/insight_sources.dart';
import 'package:memex/data/services/timeline_card_event_publisher.dart';
import 'package:memex/data/services/user_stats_service.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/user_stats_model.dart';
import 'package:memex/utils/user_storage.dart';
import '../../../utils/logger.dart';

class KnowledgeInsightSkill extends Skill {
  KnowledgeInsightSkill({super.forceActivate, bool review = false})
      : super(
          name: "update_knowledge_insight",
          description: review
              ? 'Review existing Knowledge Insights and save supported changes using completed Timeline records or PKM notes.'
              : "Creates, updates, or removes Knowledge Insight cards: the chart-style visualizations (trends, breakdowns, recaps, comparisons) that surface patterns across many of the user's Timeline Cards, each rendered from a template and backed by the `card.fact` records it draws on. "
                  "Use when the user wants a cross-record insight, chart, recap, or trend, or when an existing insight card needs revising or deleting. "
                  "Not for single-record timeline cards: use manage_timeline_card for those.",
          systemPrompt: (review
                  ? Prompts.knowledgeInsightReviewPrompt
                  : Prompts.knowledgeInsightSkillPrompt)(
              UserStorage.l10n.knowledgeInsightLanguageInstruction),
          tools: [
            buildGetExistsKnowledgeInsightCardsTool(),
            buildSaveKnowledgeInsightCardsTool(review: review),
            if (!review) buildDeleteKnowledgeInsightCardTool(),
            if (!review) buildDeleteKnowledgeInsightTagsTool(),
            buildGetAvailableTemplatesTool(),
            buildGetUserActivityStatsTool(),
          ],
        );
}

class ChartData {
  final String?
      id; // Optional ID, if null, a new one will be generated or derived from title
  final String? templateId;
  final String? title;
  final String? insight;
  final String? type; // 'add' or 'update'
  final Map<String, dynamic>? data;
  final List<String>? relatedFacts;
  final List<String>? relatedPkm;
  final bool? pinned;
  final double? sortOrder;
  final List<String>? tags;

  ChartData({
    this.id,
    this.templateId,
    this.title,
    this.insight,
    this.type,
    this.data,
    this.relatedFacts,
    this.relatedPkm,
    this.pinned,
    this.sortOrder,
    this.tags,
  });

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        if (templateId != null) 'template_id': templateId,
        if (title != null) 'title': title,
        if (insight != null) 'insight': insight,
        if (type != null) 'type': type,
        if (data != null) 'data': data,
        if (relatedFacts != null) 'related_facts': relatedFacts,
        if (relatedPkm != null) 'related_pkm': relatedPkm,
        if (pinned != null) 'pinned': pinned,
        if (sortOrder != null) 'sort_order': sortOrder,
        if (tags != null) 'tags': tags,
      };

  factory ChartData.fromJson(Map<String, dynamic> json) {
    return ChartData(
      id: json['id'] as String?,
      templateId: json['template_id'] as String?,
      title: json['title'] as String?,
      insight: json['insight'] as String?,
      type: json['type'] as String?,
      data: json['data'] as Map<String, dynamic>?,
      relatedFacts: (json['related_facts'] as List?)?.cast<String>(),
      relatedPkm: (json['related_pkm'] as List?)?.cast<String>(),
      pinned: json['pinned'] as bool?,
      sortOrder: (json['sort_order'] as num?)?.toDouble(),
      tags: (json['tags'] as List?)?.cast<String>(),
    );
  }
}

Tool buildGetExistsKnowledgeInsightCardsTool() {
  return Tool(
    name: 'get_exists_knowledge_insight_cards',
    description: Prompts.knowledgeInsightToolGetKnowledgeInsightDataDescription,
    parameters: {
      'type': 'object',
      'properties': {},
    },
    executable: () async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];

      try {
        final cards = await fileSystem.listKnowledgeInsightCards(userId);
        if (cards.isEmpty) {
          return "No existing knowledge insight cards found.";
        }
        return jsonEncode(cards);
      } catch (e, st) {
        logger.warning('Failed to get knowledge insight data', e, st);
        rethrow;
      }
    },
  );
}

Tool buildDeleteKnowledgeInsightCardTool() {
  return Tool(
    name: 'delete_knowledge_insight_card',
    description: 'Delete a knowledge insight card by its ID.',
    parameters: {
      'type': 'object',
      'properties': {
        'card_id': {
          'type': 'string',
          'description': 'The ID of the card to delete.',
        },
      },
      'required': ['card_id'],
    },
    executable: (String cardId) async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];

      final denied = await gateMutatingToolCall(
        toolName: 'delete_knowledge_insight_card',
        summary: cardId,
      );
      if (denied != null) return denied;

      try {
        final success =
            await fileSystem.deleteKnowledgeInsightCard(userId, cardId);
        if (success) {
          _emitKnowledgeInsightChanged(cardId);
          return "Card $cardId deleted successfully.";
        }
        throw StateError(
            "Failed to delete card $cardId (File not found or error).");
      } catch (e, st) {
        logger.warning('Failed to delete knowledge insight card', e, st);
        rethrow;
      }
    },
  );
}

Tool buildDeleteKnowledgeInsightTagsTool() {
  return Tool(
    name: 'delete_knowledge_insight_tags',
    description:
        'Delete unused insight tags to keep the tag list clean and prevent them from appearing in the UI.',
    parameters: {
      'type': 'object',
      'properties': {
        'tags': {
          'type': 'array',
          'description': 'List of tag names to delete.',
          'items': {'type': 'string'}
        },
      },
      'required': ['tags'],
    },
    executable: (List<dynamic> tags) async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];

      final denied = await gateMutatingToolCall(
        toolName: 'delete_knowledge_insight_tags',
        summary: tags.map((tag) => tag.toString()).join(', '),
      );
      if (denied != null) return denied;

      try {
        final tagList = tags.cast<String>();
        await fileSystem.deleteInsightTags(userId, tagList);
        _emitKnowledgeInsightChanged('');
        return "Successfully deleted tags: ${tagList.join(', ')}";
      } catch (e, st) {
        logger.warning('Failed to delete insight tags', e, st);
        rethrow;
      }
    },
  );
}

final _invalidInsightName = RegExp(r'[/\\:*?"<>|\x00-\x1f]');
final _relatedFactId = RegExp(r'^\d{4}/\d{2}/\d{2}\.md#ts_\d+$');

/// Validate the complete batch before writing its first item. The list of
/// candidates in the prompt is only a sample, never authority to cite a file.
Future<void> _prepareReview(FileSystemService files, String uid,
    List<Map<String, dynamic>> patches) async {
  if (patches.isEmpty) throw ArgumentError('No insights supplied.');
  final ids = <String>{};
  final checkedFacts = <String>{};
  for (final patch in patches) {
    if (patch.containsKey('pinned') || patch.containsKey('sort_order')) {
      throw ArgumentError('Omit pinned and sort_order during insight review.');
    }
    final data = patch['data'];
    if (data is Map &&
        const ['related_facts', 'related_pkm', 'pinned', 'sort_order']
            .any(data.containsKey)) {
      throw ArgumentError(
          'Keep source and ordering metadata out of template data.');
    }
    final id = patch['id'];
    if (id is! String ||
        id.isEmpty ||
        id.trim() != id ||
        id.startsWith('.') ||
        id.endsWith('.') ||
        id.toLowerCase().endsWith('.yaml') ||
        _invalidInsightName.hasMatch(id) ||
        !ids.add(id.toLowerCase())) {
      throw ArgumentError('Use a distinct insight ID without a file path.');
    }
    final previous = await files.readKnowledgeInsightCard(uid, id);
    if (patch['type'] != (previous == null ? 'add' : 'update')) {
      throw ArgumentError('Check the insight ID and add/update operation.');
    }
    // An empty array alone never discards an existing source. It may remove
    // stale entries only when the caller explicitly supplies other evidence
    // and that evidence also passes validation before any writes.
    bool replacing(String field, String other) =>
        previous != null &&
        patch[field] is List &&
        (patch[field] as List).isEmpty &&
        patch[other] is List &&
        (patch[other] as List).isNotEmpty;
    final replaceFacts = replacing('related_facts', 'related_pkm');
    final replaceNotes = replacing('related_pkm', 'related_facts');
    List<String> references(String field) {
      final incoming = patch[field];
      if (incoming is List && incoming.isEmpty) patch.remove(field);
      return ((patch[field] ?? previous?[field]) as List?)
              ?.cast<String>()
              .toList() ??
          const [];
    }

    final facts = references('related_facts');
    final notes = references('related_pkm');
    if (facts.isEmpty && notes.isEmpty) {
      throw ArgumentError('Cite a completed fact or a readable PKM note.');
    }
    if (notes.length > 24) {
      throw ArgumentError('Use up to 24 existing PKM-relative Markdown paths.');
    }
    final validNotes = await validInsightNotes(files, uid, notes);
    if (validNotes.length != notes.toSet().length) {
      if (!replaceNotes) {
        throw ArgumentError('Cite readable Markdown notes only. To replace '
            'unavailable notes, pass related_pkm: [] with valid related_facts.');
      }
      patch['related_pkm'] = validNotes;
    }
    for (final fact in facts) {
      if (checkedFacts.contains(fact)) continue;
      final card = _relatedFactId.hasMatch(fact)
          ? await files.readCardFile(uid, fact)
          : null;
      if (card == null || card.factId != fact || !isInsightFact(card)) {
        if (replaceFacts) continue;
        throw ArgumentError('Cite completed original facts only. To replace '
            'unavailable facts, pass related_facts: [] with valid related_pkm.');
      }
      checkedFacts.add(fact);
    }
    if (replaceFacts) {
      patch['related_facts'] = facts.where(checkedFacts.contains).toList();
    }
    // Validate the effective native template even for a partial patch.
    for (final field in ['title', 'insight']) {
      if (previous != null && patch[field] == null) continue;
      final value = patch[field];
      if (value is! String || value.trim().isEmpty) {
        throw ArgumentError('An insight requires a nonempty $field.');
      }
    }
    if (previous != null && data == null && patch['template_id'] == null) {
      continue;
    }
    patch['template_id'] ??= previous?['template_id'];
    if (patch['template_id'] == null || (previous == null && data == null)) {
      throw ArgumentError('Supply a native template and template_data_json.');
    }
    patch['data'] = <String, dynamic>{
      ...?previous?['data'] as Map<String, dynamic>?,
      ...?patch['data'] as Map<String, dynamic>?,
    };
  }
}

Tool buildSaveKnowledgeInsightCardsTool({bool review = false}) {
  return Tool(
    name: 'save_knowledge_insight_cards',
    description: Prompts.knowledgeInsightToolUpdateInsightChartsDescription,
    parameters: Prompts.knowledgeInsightSaveParameters(review: review),
    executable: (List<dynamic> cards) async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];

      final denied = await gateMutatingToolCall(
        toolName: 'save_knowledge_insight_cards',
        summary: '${cards.length} insight card(s)',
      );
      if (denied != null) return denied;

      final patches = cards.map((c) {
        final cardMap = Map<String, dynamic>.of(c as Map<String, dynamic>);
        if (!review) cardMap.remove('related_pkm');
        if (cardMap.containsKey('template_data_json') &&
            cardMap['template_data_json'] is String) {
          try {
            cardMap['data'] =
                jsonDecode(cardMap['template_data_json'] as String);
          } catch (e) {
            throw Exception(
                'Failed to decode template_data_json for card ID ${cardMap['id']}: $e');
          }
          cardMap.remove('template_data_json');
        }
        return cardMap;
      }).toList();
      if (review) await _prepareReview(fileSystem, userId, patches);
      final chartObjects = patches.map(ChartData.fromJson).toList();

      // Helper function to get available template IDs
      Future<Set<String>> getAvailableTemplateIds() async {
        return nativeWidgets.map((w) => w.id).toSet();
      }

      final availableTemplateIds = await getAvailableTemplateIds();

      // Validate template IDs
      final notSupportedTemplateIds = chartObjects
          .where((chart) =>
              chart.templateId != null &&
              !availableTemplateIds.contains(chart.templateId))
          .toList();
      if (notSupportedTemplateIds.isNotEmpty) {
        throw ArgumentError(
            "Template IDs ${notSupportedTemplateIds.map((t) => t.templateId).join(", ")} do not exist. Please check available templates using 'get_available_insight_card_templates' tool.");
      }

      // Validate data against schema
      for (final chart in chartObjects) {
        if (chart.templateId != null && chart.data != null) {
          final widgetDef =
              nativeWidgets.firstWhere((w) => w.id == chart.templateId);
          final error = widgetDef.validator(chart.data!);
          if (error != null) {
            throw ArgumentError(
                "Validation failed for card (id: ${chart.id}, template: ${chart.templateId}): $error");
          }
        }
        // The ordinary card workflow still requires Timeline references.
        if (review) continue;
        if (chart.type == 'add') {
          if (chart.relatedFacts == null || chart.relatedFacts!.isEmpty) {
            throw ArgumentError(
                "`related_facts` is REQUIRED and must not be empty for new insight cards (id: ${chart.id}). Please provide at least one related fact ID.");
          }
        } else if (chart.type == 'update') {
          // For updates, if provided, it must be non-empty
          if (chart.relatedFacts != null && chart.relatedFacts!.isEmpty) {
            throw ArgumentError(
                "`related_facts` cannot be set to empty (id: ${chart.id}). Please provide valid related fact IDs or omit the field to keep existing facts.");
          }
        }
      }

      final updatedIds = <String>[];
      final createdIds = <String>[];

      try {
        for (final chart in chartObjects) {
          String cardId = chart.id ?? '';
          bool isNew = false;
          Map<String, dynamic> existingData = {};

          if (cardId.isEmpty) {
            throw Exception('Card ID must be provided for all operations.');
          }

          if (chart.type == 'add') {
            final existing =
                await fileSystem.readKnowledgeInsightCard(userId, cardId);
            if (existing != null) {
              throw Exception(
                  'Card with ID $cardId already exists. Cannot add.');
            }
            createdIds.add(cardId);
            isNew = true;
          } else if (chart.type == 'update') {
            final existing =
                await fileSystem.readKnowledgeInsightCard(userId, cardId);
            if (existing == null) {
              throw Exception('Card with ID $cardId not found. Cannot update.');
            }
            existingData = existing;
            updatedIds.add(cardId);
            isNew = false;
          } else {
            throw Exception(
                'Invalid operation type: ${chart.type}. Must be "add" or "update".');
          }

          var newData = chart.toJson();

          // Apply auto-sort logic if new
          if (isNew) {
            try {
              final allCards =
                  await fileSystem.listKnowledgeInsightCards(userId);
              int minSortOrder = 0;
              if (allCards.isNotEmpty) {
                final orders = allCards
                    .map((c) => (c['sort_order'] as num? ?? 0).toInt())
                    .toList();
                if (orders.isNotEmpty) {
                  minSortOrder =
                      orders.reduce((min, val) => val < min ? val : min);
                }
              }
              newData['sort_order'] = minSortOrder - 1;
            } catch (e) {
              logger.warning('Failed to auto-calculate sort order: $e');
            }
          }

          // Merge data if it's an update
          final Map<String, dynamic> finalData;
          if (isNew) {
            finalData = newData;
          } else {
            // Incremental update: merge fields
            finalData = Map<String, dynamic>.from(existingData);
            newData.forEach((key, value) {
              if (key == 'data' &&
                  value is Map &&
                  finalData['data'] is Map<String, dynamic>) {
                // Deep merge for 'data' field
                finalData['data'] = {
                  ...finalData['data'] as Map<String, dynamic>,
                  ...value as Map<String, dynamic>
                };
              } else {
                finalData[key] = value;
              }
            });
          }

          finalData['id'] = cardId; // Ensure ID is saved
          finalData['updated_at'] = DateTime.now().toIso8601String();

          await fileSystem.writeKnowledgeInsightCard(userId, cardId, finalData);

          // Log event
          try {
            final cardPath = 'KnowledgeInsights/Cards/$cardId.yaml';
            if (isNew) {
              await fileSystem.eventLogService.logFileCreated(
                userId: userId,
                filePath: cardPath,
                description: 'Agent created knowledge insight card',
                metadata: {'card_id': cardId, 'title': finalData['title']},
              );
            } else {
              await fileSystem.eventLogService.logFileModified(
                userId: userId,
                filePath: cardPath,
                description: 'Agent updated knowledge insight card',
                metadata: {'card_id': cardId, 'title': finalData['title']},
              );
            }
          } catch (e) {
            // Event logging failure should not break tool
          }
        }

        // Collect and save all unique tags
        final allTags = <String>{};
        for (final chart in chartObjects) {
          if (chart.tags != null) {
            allTags.addAll(chart.tags!);
          }
        }
        if (allTags.isNotEmpty) {
          await fileSystem.saveInsightTags(userId, allTags.toList());
        }

        _emitKnowledgeInsightChanged(
          createdIds.isNotEmpty
              ? createdIds.first
              : updatedIds.isNotEmpty
                  ? updatedIds.first
                  : '',
        );

        final addedSummaryCards = <Map<String, dynamic>>[];
        final updatedSummaryCards = <Map<String, dynamic>>[];
        for (final chart in chartObjects) {
          final info = <String, dynamic>{
            'id': chart.id ?? '',
            'title': chart.title ?? '',
          };
          if (chart.type == 'add') {
            addedSummaryCards.add(info);
          } else if (chart.type == 'update') {
            updatedSummaryCards.add(info);
          }
        }

        // Track added/updated cards in state metadata for run debugging.
        try {
          final state = AgentCallToolContext.current!.state;
          final tracker =
              state.metadata['insight_updates'] as Map<String, dynamic>? ??
                  {'added': [], 'updated': []};
          final addedList =
              List<Map<String, dynamic>>.from(tracker['added'] ?? []);
          final updatedList =
              List<Map<String, dynamic>>.from(tracker['updated'] ?? []);

          addedList.addAll(addedSummaryCards);
          updatedList.addAll(updatedSummaryCards);
          state.metadata['insight_updates'] = {
            'added': addedList,
            'updated': updatedList
          };
        } catch (e) {
          logger.warning('Failed to track insight updates in state: $e');
        }

        if (!review) {
          try {
            await _createInsightSummaryTimelineCard(
              userId: userId,
              addedCards: addedSummaryCards,
              updatedCards: updatedSummaryCards,
            );
          } catch (e) {
            logger
                .warning('Failed to create insight summary timeline card: $e');
          }
        }

        return AgentToolResult(
          content: TextPart(Prompts.knowledgeInsightToolSuccessUpdate(
              createdIds.length, createdIds, updatedIds.length, updatedIds)),
          metadata: {
            'artifacts': [
              for (final info in addedSummaryCards)
                if ((info['id']?.toString().trim() ?? '').isNotEmpty)
                  ChatArtifact.knowledgeInsight(
                    insightId: info['id'].toString(),
                    title: info['title']?.toString(),
                    updated: false,
                  ).toJson(),
              for (final info in updatedSummaryCards)
                if ((info['id']?.toString().trim() ?? '').isNotEmpty)
                  ChatArtifact.knowledgeInsight(
                    insightId: info['id'].toString(),
                    title: info['title']?.toString(),
                    updated: true,
                  ).toJson(),
            ],
          },
        );
      } catch (e) {
        logger.severe('Failed to update knowledge insight cards: $e');
        throw Exception('Failed to update knowledge insight cards: $e');
      }
    },
  );
}

void _emitKnowledgeInsightChanged(String insightId) {
  EventBusService.instance.emitEvent(
    NewInsightMessage(insightId: insightId, html: ''),
  );
}

Future<void> _createInsightSummaryTimelineCard({
  required String userId,
  required List<Map<String, dynamic>> addedCards,
  required List<Map<String, dynamic>> updatedCards,
}) async {
  if (addedCards.isEmpty && updatedCards.isEmpty) return;

  final fileSystem = FileSystemService.instance;
  final now = DateTime.now();
  final timestamp = now.millisecondsSinceEpoch ~/ 1000;
  final factId = await fileSystem.allocateCardFactId(userId);
  final cardData = CardData(
    factId: factId,
    createdAt: timestamp,
    title: UserStorage.l10n.knowledgeNewDiscovery,
    timestamp: timestamp,
    status: 'completed',
    tags: const ['insight'],
    uiConfigs: [
      UiConfig(
        templateId: 'insight_summary',
        data: {
          'added_insight_cards': addedCards,
          'updated_insight_cards': updatedCards,
        },
      ),
    ],
  );

  final saved = await fileSystem.safeWriteCardFile(userId, factId, cardData);
  if (!saved) {
    throw StateError('Failed to write insight summary timeline card $factId');
  }
  await emitTimelineCardAdded(
    userId: userId,
    cardId: factId,
    cardData: cardData,
  );
}

// buildGetUserPinnedInsightTemplatesTool removed

Tool buildGetAvailableTemplatesTool() {
  return Tool(
    name: 'get_available_insight_card_templates',
    description: Prompts.knowledgeInsightToolGetAvailableTemplatesDescription,
    parameters: {
      'type': 'object',
      'properties': {},
    },
    executable: () async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];

      List<String> tags = [];

      try {
        tags = await fileSystem.readInsightTags(userId);
      } catch (e) {
        logger.warning('Failed to read insight tags: $e');
      }

      final buffer = StringBuffer();
      buffer.writeln('# Available Insight Templates');
      buffer.writeln(
          'Here are the available native templates you can use to generate insight cards.');
      buffer.writeln(
          '\nIMPORTANT: When calling `save_knowledge_insight_cards` tool, you MUST construct the data object matching the `Data Structure` (TypeScript definitions) below. Then, you MUST serialize this object into a JSON string and pass it to the `template_data_json` field.');

      // 1. Native Widgets (System)
      for (final widget in nativeWidgets) {
        buffer.writeln('\n## Template: `${widget.id}`');
        buffer.writeln('**Description**: ${widget.description}');
        buffer.writeln('**Data Structure**:');
        buffer.writeln('```ts');
        buffer.writeln(widget.promptStructure.trim());
        buffer.writeln('```');
      }

      // 2. Existing Tags
      if (tags.isNotEmpty) {
        buffer.writeln('\n# Existing Tags');
        buffer.writeln('The following tags are already in use in the system:');
        buffer.writeln(tags.map((t) => '- $t').join('\n'));
      } else {
        buffer.writeln('\n# Existing Tags');
        buffer.writeln('(No tags found)');
      }

      return buffer.toString();
    },
  );
}

Tool buildGetUserActivityStatsTool() {
  return Tool(
    name: 'get_user_activity_stats',
    description:
        'Get deterministic user-facing activity statistics for recent recording, card, PKM, insight, and todo activity. Use this as read-only evidence when explaining trends or creating recap insight cards.',
    parameters: {
      'type': 'object',
      'properties': {
        'days': {
          'type': 'integer',
          'description':
              'Number of recent calendar days to include. Defaults to 7. Maximum 90.',
        },
      },
    },
    executable: (int? days) async {
      final logger = getLogger('KnowledgeInsightSkill');
      final fileSystem = FileSystemService.instance;
      final userId = AgentCallToolContext.current!.state.metadata['userId'];
      final safeDays = (days ?? 7).clamp(1, 90).toInt();

      try {
        final snapshot =
            await UserStatsService(fileSystemService: fileSystem).fetchSnapshot(
          userId: userId,
          range: UserStatsDateRange.lastDays(safeDays),
        );
        return jsonEncode(snapshot.toJson());
      } catch (e, st) {
        logger.warning('Failed to get user activity stats', e, st);
        rethrow;
      }
    },
  );
}
