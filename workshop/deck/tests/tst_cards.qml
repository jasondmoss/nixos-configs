/*
    Tests for the four Deck cards (plasmoids/common/*Card.qml), fed fake
    agent payloads instead of polling deck-agent.

    The desktop opens a widget's context menu only when a right-click falls
    through the widget to the containment. Qt Quick Controls panes (Page,
    PlasmaExtras.Representation, PlasmoidHeading, ScrollView) accept every
    mouse button, so a card's list must not sit in a ScrollView. The
    MouseArea under the cards stands in for the containment. The wheel and
    Gulp tail-follow cases guard what the ScrollView used to provide.

    QML_IMPORT_PATH=/run/current-system/sw/lib/qt-6/qml QT_QPA_PLATFORM=offscreen \
        qmltestrunner -input tests/tst_cards.qml

    Outside Plasma i18n() has no translation domain, so expect a stream of
    KLocalizedString warnings.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtTest

import "../plasmoids/common"

Item {
    id: root

    width: 1280
    height: 480

    MouseArea {
        id: containment

        property int rightClicks: 0

        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        onPressed: rightClicks++
    }

    Row {
        GitCard {
            id: gitCard

            width: 320
            height: root.height
            port: 9
            interval: 5
            trackPhpStorm: false
            showUntracked: true
            showPath: true
            idleWhenNoProject: false
            polling: false
        }

        GulpCard {
            id: gulpCard

            width: 320
            height: root.height
            port: 9
            trackPhpStorm: false
            fontSize: 11
            wrapLines: false
            maxLines: 500
            idleWhenNoProject: false
            polling: false
        }

        CircleCiCard {
            id: ciCard

            width: 320
            height: root.height
            port: 9
            interval: 30
            trackPhpStorm: false
            maxPipelines: 20
            showJobs: true
            showSubject: true
            idleWhenOffWork: false
            polling: false
        }

        PantheonCard {
            id: pantheonCard

            width: 320
            height: root.height
            port: 9
            interval: 30
            trackPhpStorm: false
            follow: 0
            pinnedSite: ""
            maxWorkflows: 40
            idleWhenOffWork: false
            polling: false
        }
    }

    TestCase {
        name: "DeckCards"
        when: windowShown

        readonly property double now: Date.now() / 1000

        // The card's DeckClient: the child with an `endpoint` property.
        function clientOf(card) {
            for (const child of card.children) {
                if (child.endpoint !== undefined) {
                    return child;
                }
            }
            return null;
        }

        // The card's scrolling list: the only ListView in it.
        function listOf(item) {
            for (const child of item.children) {
                if (typeof child.positionViewAtEnd === "function") {
                    return child;
                }
                const found = listOf(child);
                if (found) {
                    return found;
                }
            }
            return null;
        }

        function feed(card, payload) {
            const client = clientOf(card);
            verify(client);
            client.payload = payload;
            client.online = true;
        }

        function gitPayload() {
            const files = [];
            for (let i = 0; i < 40; i++) {
                files.push({ path: "web/themes/custom/site/file" + i + ".scss", status: "M", label: "modified" });
            }
            return {
                available: true, branch: "main", upstream: "origin/main", ahead: 0, behind: 0, stashes: 0,
                dirty: true, root: "/tmp/site", project: { title: "Site", short: "~/site" },
                fetch_enabled: false, fetched_at: null,
                counts: { staged: 0, unstaged: files.length, untracked: 0, conflicts: 0 },
                conflicts: [], staged: [], unstaged: files, untracked: [],
                last_commit: { hash: "abc1234", subject: "Commit", time: now - 600 },
            };
        }

        function gulpLines(from, count) {
            const lines = [];
            for (let i = from; i < from + count; i++) {
                lines.push({ seq: i, html: "[12:00:00] line " + i, text: "[12:00:00] line " + i });
            }
            return lines;
        }

        function gulpPayload(from, count) {
            return {
                state: "watching", available: true, label: "gulp default", theme: "site", others: [], error: null,
                project: { path: "/tmp/site", title: "Site" },
                seq: from + count - 1, lines: gulpLines(from, count),
            };
        }

        function ciPayload() {
            const pipelines = [];
            for (let i = 0; i < 20; i++) {
                pipelines.push({
                    repo: "site", number: 100 + i, branch: "main", status: "success", created: now - 60 * i,
                    url: "", subject: "Commit " + i, actor: "me",
                    workflows: [{ name: "build", status: "success", duration: 90, url: "", jobs: [] }],
                });
            }
            return { configured: true, error: null, org: "gh/org", updated_at: now, running: 0, pipelines: pipelines };
        }

        function pantheonPayload() {
            const workflows = [];
            for (let i = 0; i < 40; i++) {
                workflows.push({ workflow: "Deploy code", env: "dev", user: "Pantheon", status: "succeeded",
                                 time: "12s", started_at: now - 3600 - i, finished_at: now - 3600 + 12 - i });
            }
            return {
                configured: true, error: null, follow: "pipeline", source: { repo: "site" },
                site: { label: "Site", name: "site", plan: "Basic", framework: "drupal" },
                envs: [{ id: "dev", label: "Dev" }, { id: "test", label: "Test" }, { id: "live", label: "Live" }],
                workflows: workflows,
            };
        }

        function rightClick(x, y) {
            containment.rightClicks = 0;
            mousePress(root, x, y, Qt.RightButton);
            mouseRelease(root, x, y, Qt.RightButton);
            return containment.rightClicks;
        }

        function centreOf(item) {
            return item.mapToItem(root, item.width / 2, item.height / 2);
        }

        function initTestCase() {
            feed(gitCard, gitPayload());
            feed(ciCard, ciPayload());
            feed(pantheonCard, pantheonPayload());
            const gulp = gulpPayload(1, 200);
            feed(gulpCard, gulp);
            gulpCard.ingest(gulp);
            waitForRendering(root);
        }

        function test_listsShown_data() {
            return [
                { tag: "git", card: gitCard },
                { tag: "gulp", card: gulpCard },
                { tag: "circleci", card: ciCard },
                { tag: "pantheon", card: pantheonCard },
            ];
        }

        // Every list is on screen and longer than its view, so the other
        // cases click and scroll over real rows.
        function test_listsShown(data) {
            const list = listOf(data.card);
            verify(list);
            verify(list.visible);
            verify(list.height > 60, "list height " + list.height);
            verify(list.contentHeight > list.height, "content " + list.contentHeight + " in " + list.height);
        }

        function test_rightClickOnListReachesDesktop_data() {
            return test_listsShown_data();
        }

        function test_rightClickOnListReachesDesktop(data) {
            const p = centreOf(listOf(data.card));
            compare(rightClick(p.x, p.y), 1);
        }

        function test_rightClickOnHeaderReachesDesktop_data() {
            return test_listsShown_data();
        }

        function test_rightClickOnHeaderReachesDesktop(data) {
            const p = data.card.mapToItem(root, 40, 12);
            compare(rightClick(p.x, p.y), 1);
        }

        function test_wheelScrollsList_data() {
            return [
                { tag: "git", card: gitCard },
                { tag: "circleci", card: ciCard },
                { tag: "pantheon", card: pantheonCard },
            ];
        }

        function test_wheelScrollsList(data) {
            const list = listOf(data.card);
            list.positionViewAtBeginning();
            const start = list.contentY;
            const p = centreOf(list);
            mouseWheel(root, p.x, p.y, 0, -120);
            tryVerify(() => list.contentY > start + 10, 2000, "contentY " + list.contentY);
        }

        // Tail mode: the log follows new lines until the wheel leaves the
        // bottom, holds still while scrolled back, and follows again once
        // scrolled to the end.
        function test_gulpTailFollow() {
            const list = listOf(gulpCard);
            gulpCard.autoScroll = true;
            gulpCard.ingest(gulpPayload(201, 50));
            tryVerify(() => list.atYEnd, 2000, "follows new lines");

            const p = centreOf(list);
            mouseWheel(root, p.x, p.y, 0, 120);
            tryVerify(() => !gulpCard.autoScroll, 2000, "wheel up pauses following");
            wait(500);
            const held = list.contentY;
            gulpCard.ingest(gulpPayload(251, 20));
            wait(100);
            compare(list.contentY, held, "paused log holds still");

            for (let i = 0; i < 20 && !list.atYEnd; i++) {
                mouseWheel(root, p.x, p.y, 0, -1200);
                wait(50);
            }
            tryVerify(() => gulpCard.autoScroll, 2000, "back at the bottom resumes following");
            gulpCard.ingest(gulpPayload(271, 20));
            tryVerify(() => list.atYEnd, 2000, "follows again");
        }
    }
}
