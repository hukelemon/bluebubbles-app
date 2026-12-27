import 'package:bluebubbles/app/layouts/conversation_list/pages/search/search_models.dart';
import 'package:bluebubbles/app/layouts/conversation_view/pages/conversation_view.dart';
import 'package:bluebubbles/database/database.dart';
import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:flutter/material.dart';

/// Up to this many newer messages, the whole stretch down to the target is loaded so the chat scrolls without gaps.
/// Beyond it, only the messages around the target are loaded, like opening a search result.
const int _contiguousLimit = 500;

/// Opens [chat] at [message] and highlights it. [context] must belong to the page being left.
Future<void> showMessageInChat(BuildContext context, Chat chat, Message message) async {
  if (chat.id == null || message.guid == null || message.dateCreated == null) return;

  final query = (Database.messages.query(Message_.dateDeleted
          .isNull()
          .and(Message_.dateCreated.greaterThan(message.dateCreated!.millisecondsSinceEpoch)))
        ..link(Message_.chat, Chat_.id.equals(chat.id!)))
      .build();
  final newer = query.count();
  query.close();

  MessagesService? service;
  if (newer > _contiguousLimit) {
    service = maybeFindMessagesSvc(chat.guid) ?? MessagesService(chat.guid);
    service.method = SearchMode.local.name;
    service.struct.addMessages([message]);
  }

  await NavigationSvc.pushAndRemoveUntil(
    context,
    ConversationView(chat: chat, customService: service, initialScrollToGuid: message.guid),
    (route) => route.isFirst,
  );
}
