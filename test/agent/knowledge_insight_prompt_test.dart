import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/prompts.dart';

void main() {
  group('Knowledge insight language prompts', () {
    const zhInstruction =
        '**Important**: All output text must be in **zh-CN (Simplified Chinese)**.';

    test('skill prompt interpolates the configured language instruction', () {
      final prompt = Prompts.knowledgeInsightSkillPrompt(
        zhInstruction,
      );

      expect(prompt, contains(zhInstruction));
      expect(prompt, isNot(contains(r'$instruction')));
      expect(prompt, contains('save_knowledge_insight_cards'));
      expect(
          prompt, isNot(contains('Use the `update_knowledge_insight` tool')));
    });

    test('review explains real source discovery, note-only saves and updates',
        () {
      final prompt = Prompts.knowledgeInsightReviewPrompt(zhInstruction);
      for (final text in [
        zhInstruction,
        'get_exists_knowledge_insight_cards',
        'list_insight_sources',
        "Today's record is never a prerequisite",
        'save_knowledge_insight_cards',
        'related_pkm',
        'related_facts',
      ]) {
        expect(prompt, contains(text));
      }
      final params = Prompts.knowledgeInsightSaveParameters(review: true);
      final item = params['properties']['cards']['items'];
      expect(item['required'], ['type', 'id']);
      expect(item['properties'], contains('related_pkm'));
      final ordinary =
          Prompts.knowledgeInsightToolUpdateInsightChartsParameters;
      expect(ordinary['properties']['cards']['items']['required'],
          contains('related_facts'));
    });
  });
}
