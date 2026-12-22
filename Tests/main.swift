import Foundation

let encoder = JSONEncoder()
let decoder = JSONDecoder()
let old = Data("""
{"id":"00000000-0000-0000-0000-000000000001","title":"Физика","createdAt":0,"updatedAt":1,
"paperStyle":"grid","pages":[{"title":"Оптика","recognizedText":"Линза"}]}
""".utf8)
var notebook = try decoder.decode(Notebook.self, from: old)
precondition(notebook.sourceBook == nil && notebook.sourcePages == nil)
precondition(notebook.pages[0].recognizedText == "Линза")
let pageID = notebook.pages[0].id
notebook.sourceBook = UUID()
notebook.sourcePages = ["14": pageID]
let reopened = try decoder.decode(Notebook.self, from: encoder.encode(notebook))
precondition(reopened == notebook && reopened.sourcePages?["14"] == pageID)

var book = LibraryBook(id: UUID(), fileName: "book.pdf", title: "Test", author: "",
                       pageCount: 1, lastPage: 0, isFavorite: false, bookmarks: [],
                       addedAt: Date(), lastOpenedAt: .distantPast)
precondition(book.progress == 0)
book.lastOpenedAt = Date()
precondition(book.progress == 1)
book.pageCount = 11
book.lastPage = 5
precondition(book.progress == 0.5)
book.lastPage = 100
precondition(book.progress == 1)

var note = BookStudyEntry(page: 1, title: "Цитата", body: "Текст", kind: "quote")
let legacy = try decoder.decode(BookStudyEntry.self, from: encoder.encode(note))
precondition(legacy.highlights == nil)
note.highlights = [HighlightBox(x: 1, y: 4, width: 40, height: 7)]
let restored = try decoder.decode(BookStudyEntry.self, from: encoder.encode(note))
precondition(restored.highlights == note.highlights)

let cards = StudyReviewParser.parse("""
### Карточка 1
**Вопрос:** Единица силы?
**Ответ:** Ньютон
Вопрос: Единица работы?
Ответ: Джоуль
### Карточка 3
Вопрос: Ошибка без ответа
""")
precondition(cards.count == 2 && cards[0].answer == "Ньютон" && cards[1].answer == "Джоуль")
precondition(StudyReviewParser.parse("Просто текст").isEmpty)
print("StudyChecks passed")

for width in [CGFloat(320), 599, 600, 768, 959, 960, 1194, 1366] {
    for detail in [false, true] {
        let layout = WorkspaceLayout(width: width, detail: detail, focus: false)
        precondition(layout.showsSidebar == (width >= 960))
        precondition(layout.showsList == (width >= 600 || !detail))
        precondition(layout.showsDetail == (width >= 600 || detail))
        if width >= 600 {
            precondition(width - layout.listWidth - (layout.showsSidebar ? 180 : 0) >= 350)
        }
        let focus = WorkspaceLayout(width: width, detail: detail, focus: true)
        precondition(focus.showsDetail && !focus.showsList && !focus.showsSidebar)
    }
}
print("Workspace layout checks passed")

// The last page cannot be removed, and deleting a linked page must not
// leave an invalid book-to-notebook mapping.
let nextPage = NotebookPage(title: "Следующая")
notebook.pages.append(nextPage)
notebook.sourcePages?["15"] = nextPage.id
precondition(notebook.removePage(UUID()) == nil)
precondition(notebook.removePage(pageID) == nextPage.id)
precondition(notebook.sourcePages?["14"] == nil)
precondition(notebook.sourcePages?["15"] == nextPage.id)
precondition(notebook.removePage(nextPage.id) == nil)
precondition(notebook.pages.count == 1)
print("Notebook page management checks passed")

let partialJSON = #"""
Ответ:
```json
[{"question":"Что означает \"{x}\"?","answer":"Обозначение"},
 {"question":"Что означает \"{x}\"?","answer":"Повтор"},
 {"question":"Второй вопрос","answer":"Второй ответ"},
 {"question":"Оборванная карточка","answer":
"""#
let recoveredCards = StudyReviewParser.parseGenerated(partialJSON)
precondition(recoveredCards.map(\.answer) == ["Обозначение", "Второй ответ"])
precondition(recoveredCards[0].question == #"Что означает "{x}"?"#)
precondition(StudyReviewParser.parse(StudyReviewParser.markdown(for: recoveredCards)).map(\.answer) ==
             recoveredCards.map(\.answer))
precondition(StudyReviewParser.parseGenerated(#"[{"question":"","answer":"Текст"}]"#).isEmpty)
precondition(StudyReviewParser.parseGenerated("Вопрос: Проверка\nОтвет: Markdown").count == 1)
print("Generated card recovery checks passed")

precondition(TranscriptOverlap.removeRepeatedPrefix(previous: "Повторяем закон Ньютона.",
                                                     next: "Закон Ньютона, затем пример.") == "затем пример.")
precondition(TranscriptOverlap.removeRepeatedPrefix(previous: "Физика и", next: "и математика") == "и математика")
precondition(WorkspaceLayout(width: 1200, detail: true, focus: false, sidebarHidden: true).showsSidebar == false)
