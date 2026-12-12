# Marble Q&A, Saturday 12 December 2026: transcript

> **Team only.** Delete this file before the repo is shared outside the team or made public.
> The people on it have not been asked about publishing it.
>
> Automatic transcript, in English and German, pasted by Mert. The speaker numbers are unreliable:
> the same number is used for Marble and for team members. Wording is unchanged, including mistakes.
> Small talk and private remarks at the start, and a short exchange about recording at the end, are left out.
> Summary and what it means for Etc.: [marble-qa-2026-12-12.md](marble-qa-2026-12-12.md)

**Speaker 3:** Okay, ich würde so fragen, so, äh, was ist so die Scope of the Task? Wie gut muss das Script funktionieren?

**Speaker 3:** Und, äh, was will er genau? Will er erstens eine Vision, wie es aufgebaut werden soll, oder hat er ein, äh, ein konkretes Scenario?

*[Left out: small talk and private remarks.]*

**Speaker 3:** Maybe it's only you speaking to all business associates, or also one of our agents who corrects some, uh, false clicks that are made by humans.

**Speaker 2:** Hmm, very good question. I wouldn't focus on that too much, because I think we would need to— I think it's a good question. It's like something that, like, people ask about, but I think at the end of the day we should assume that the— that the human is perfectly following his intent, completing the search process, right?

**Speaker 2:** I think this is, like, hard enough to basically detect the intent based on what the human does, but then, like, also doing a verifying check of this intent, verification check of this intent, of, like, whether it's been executed correctly, I would say would be too much.

**Speaker 3:** So the data science part is— okay, we might also have. A question regarding—

**Speaker 2:** Yeah, easy.

**Speaker 3:** Like the— like the accessibility— like the— the—

**Speaker 2:** I can also be—

**Speaker 3:** The event logs for the invoices.

**Speaker 2:** Ja, genau.

**Speaker 1:** Invoices klingt ziemlich scheiße, da erzählen aber viel. Wie läuft es zum Beispiel mit den Gästen?

**Speaker 3:** I would just— and I told it also to other people, depending on the workflow, if you want to stick to this workflow, I think there's no— it's not a requirement that you stick to this. You can also create synthetic data or post with it that you prefer, if it sticks to a similar format, right? And I think with regards to the interfaces, I personally would just go to Lovable and just, like, just, you know, don't waste time on it.

**Speaker 3:** Just say, like, "Hey, I want to spin up, like, a—" I don't know, like, an invoicing tool, or, like, or just create, like, 50 random— 50 random PDFs of, like, purchase orders, and then, like, just use Google Sheets or Excel, and then use maybe, like, a system of records where it will be uploaded. But I think— use Cloud Code a lot, and just, like, ask it to create free artifacts and—

**Speaker 2:** But you're going to also create our internal code, right? And we probably have to build something that's highly relevant to your use cases.

**Speaker 3:** Yeah, so, but I think the use cases, as mentioned, like, in the video and in the— so I would say a lot of use cases are somewhat like it's either customer support and customer operations, or it's a bunch of, I would say, finance accounting workflows. So anything with, like, very chunky, unstandardized input data in forms of CSVs, or maybe even better, like PDFs, or scans— Word scans, probably, in combination with, like, Excel, and then, like, some ERP input tool is, I would say, very standard. I think

**Speaker 3:** what also could be is, like, emails with, like, a certain attachment, right, that are starting point. But I think those are finance. I would say in the finance and accounting world, because I think you can quite easily replicate, let's say, the tool stack that will be used there when you—

**Speaker 2:** Can you automate the workflow in these cases, scenarios?

**Speaker 3:** What we would be automating?

**Speaker 2:** Yeah, please.

**Speaker 3:** Yeah, so, for instance, I think, like, a very big thing is you get— you're an insurance company, and you get, like, monthly updates from your insurance carriers how much insurance has been sold, so to say, for your agents, right?

**Speaker 2:** So.

**Speaker 3:** It's done to calculate the commission, right? So you get, like, you have 50 different carriers, you get those at, like, random points in time, those emails. At random points in time, you also just have to reconcile them, right?

**Speaker 3:** So you get, like, those emails, and then you have, like, the shitstorm of, like, different attachments, and they need to be, like, put into, like, Excel with, like, a standardized data format, for instance, right? And then this needs to be uploaded as a CSV, like, too.

**Speaker 3:** I would say this would be, like, a— and then maybe you write an email back. Or you just put it into Excel and write an email back.

**Speaker 3:** I would say this is, like, a standard process to automate there.

**Speaker 2:** Yeah. And for the data, we have to, like, synthesize data for these scenarios?

**Speaker 3:** So when it comes to, like, the— the— the— the, for instance, the PDFs that we talk about.

**Speaker 3:** Like, for instance, like, the data. Yeah, I would— I would personally— I would provide you with, like, the— I mean, I would probably create the same data.

**Speaker 2:** Yeah, yeah. Sure, yeah. Exactly.

**Speaker 2:** I assume you'll have questions.

**Speaker 3:** Yeah, I want to ask, like, are you generally more interested in, let's say, from end to end, like, the one half of taking the unstructured data and producing the processes, the SOPs, and, like, the structured versions of that, whatever that looks like? Or is it—

**Speaker 2:** No, we have already, right? So we have, like, the— we have the data corpus of what work is being done and how, inside this organization.

**Speaker 3:** Yeah.

**Speaker 2:** Right? And the question is, like, how can we correlate this to, like, what's being done right now during real time, right? So I can gain, like, a certain— because there might be, like, processes that are somewhat similar, somehow in, like, a similar, I would say, environment, right?

**Speaker 2:** And essentially what I want to understand is, like, hey, at what point do I have the confidence that I can confidently match what's happened in the last 1 minute, for instance, right, with a certain process that I already have in my database?

**Speaker 3:** Yeah.

**Speaker 2:** I think this is, like, the most interesting part. And then, like, the— the interface of, like, how— how is basically this brought forward?

**Speaker 3:** Yeah.

**Speaker 2:** And how do you give the human the most intuitive way to hand over this work to an agent?

**Speaker 3:** Yeah.

**Speaker 2:** I think then the execution afterward is not so interested in, because it's— it's solved, in that sense.

**Speaker 1:** So it's basically detecting what kind of action will come next after a certain move, right?

**Speaker 2:** Detecting that and detecting the handover.

**Speaker 1:** Yeah.

**Speaker 2:** And— or not— no, I mean, not detecting the handover, like, uh—

**Speaker 1:** Starting the handover.

**Speaker 2:** Yeah, or thinking about the interface of the handover.

**Speaker 1:** Yeah.

**Speaker 2:** And I think the actual interesting question there is also, which I haven't thought about before, but someone brought it up during the hackathon, which is, like, it's also the question is, like, not only detecting what's being done right now, but what is, like, the— how many steps in advance can you predict? Because if you, for instance, can only predict 2 steps in advance, even with a high confidence, it's like using Claude or another manual mode where you have to, like, accept every single thing action. It gets

**Speaker 2:** super annoying, and it makes you much slower, because then you move tabs, and you forget about it, and you go, "Oh, just fuck, it still hasn't been done," right? So I think this is also, like— I think it goes maybe beyond it, because it's quite complex, but, like, I think also this is naturally a question of, like, how much steps can I delegate at once, so to say, versus just step by step, which is not probably efficient.

**Speaker 3:** And if the agent has to figure out several steps, does it have to automate it, or send a request and ask for a human to accept it?

**Speaker 2:** So, personally, I mean, I don't know. I think— I think there should be, like, some human-in-the-loop kind of verification, right? So— which would— I mean, alone, if you think about the interface, it would be kind of weird, because how would the human know that, like, something is being— something is, like, being taken over, right?

**Speaker 2:** And I think it's quite important that you have, like, some type of transparency between, like, what an agent does and what a human does, also to gain, like, the human's trust there, yeah.

**Speaker 3:** So probably it has to figure out step next step.

**Speaker 2:** And then you say, "This is what this is my plan, this is what we're going to do."

**Speaker 3:** Yeah.

**Speaker 2:** Delegate it.

**Speaker 3:** Ask for acceptance.

**Speaker 2:** Exactly.

**Speaker 3:** Yeah.

**Speaker 2:** Yeah.

**Speaker 3:** So basically, like, the main parts is, like, on one side, the retrieval problem, where we need to retrieve the— where we have to have the confidence that we detected this— actually this process, and we know usually this process, the next 10 steps look kind of like this, and then this is how, like, confidence. But then the other part is how to make this feel very natural to the user.

**Speaker 2:** Exactly, yeah.

**Speaker 3:** Make them feel like, "You know what? Like, please do this for me. Like, I know I can trust you.

**Speaker 3:** You make it easy for me." And—

**Speaker 2:** Exactly.

**Speaker 3:** But I still feel involved, kind of, because—

**Speaker 2:** Exactly, yeah.

**Speaker 3:** I want to be there.

**Speaker 2:** Exactly.

**Speaker 3:** Yeah, that makes sense.

**Speaker 2:** I think this is, like, for— and I think this is generally, like, the multiple question in AI, right? Because you have, like, I would say, most of the interfaces, you need to be proactive, right? Whether it's in Claude or whatever.

**Speaker 2:** Like, most of the work can be automated with Claude. It's not about the tech technology.

**Speaker 2:** It's more about, like, some human needs to realize what they're working on, that they can have purchase prompt in Claude and automate it. But this is probably, like, it's much more change management needed than being proactive there, right?

**Speaker 2:** So I think it's a very big question in AI. You know, you see Instinct, it's great with WhatsApp, right, but it's probably not great for a work interface.

**Speaker 2:** Also, it doesn't capture as much data of what I'm doing. So, yeah, I think at some point we'll converge towards— everything will converge towards this interface that we described it, right?

**Speaker 3:** Thank you for your question.

**Speaker 2:** Of course. Of course. Where do you sit?

**Speaker 3:** In room 13. I don't know if you—

**Speaker 1:** All the way in the back.

**Speaker 3:** In the way in the back. Nice.

**Speaker 2:** Thank you. See you later.

**Speaker 3:** See you later.

**Speaker 2:** Bye.

**Speaker 3:** Wenn ihr da seid, wir haben noch 2 Klassen.

**Speaker 2:** Doch, wir wollten—

**Speaker 3:** Ja, wir wollten auch einfach fragen, jetzt haben wir schon mal ein bisschen was in der Zeit aufgeschnappt.

**Speaker 2:** Ja.

**Speaker 3:** Aber wir haben uns auch einfach noch mal gefragt, wie ihr judgt ein bisschen, wo die Angles sind, wie wir vielleicht uns ein bisschen differentiieren können. Ich habe das Gefühl, wir gehen jetzt alle ein bisschen so eine ähnliche Richtung.

**Speaker 2:** Ja.

**Speaker 3:** Ja, es ist spannend, weil eigentlich auch—

**Speaker 2:** Es geht ein bisschen einfach über Interface, wie involviere ich jetzt den Human? Wie hole ich den ab? Oder was ist so der Point, wo ihr dann entscheidet, okay, das ist vielleicht jetzt die geilere Lösung?

**Speaker 2:** Weil ich glaube, was wir jetzt machen wollen, ist schon der Converge so ein bisschen.

**Speaker 3:** Ja, also ich glaube, safe, dass die Aufgabenstellung des Interface an sich irgendwie korreliert. Ich glaube, ich glaube, so A, ich glaube, so auf Interface-Ebene kann man sich viel absetzen. Ich glaube, da gibt es sehr viele mögliche Wege, das zu lösen.

**Speaker 3:** Ich glaube, ich glaube, so das ist ein bisschen die Frage— ich glaube, das ist so ein bisschen die Frage: Abwürzt ihr die Daten, die in dem Repo sind?

**Speaker 2:** Das wäre jetzt auch eine Frage gewesen, ob wir vielleicht noch mal einen anderen Use Case nehmen, anstatt das Accounting-Beispiel.

**Speaker 3:** Ja, ich glaube, so die Use Case ist die eine Frage, das andere ist halt aber, das geht das jetzt wieder unter. Ich glaube, das Medium der Daten ist nicht ganz— man kann es streamen, so.

**Speaker 1:** Ja, ich meine, ich finde, es sollte offen sein. Also wenn ihr einfach von euch sagt, hey, du hast einen richtig geilen Use Case für so dieses Thema, was wir sagen, also, hey, du arbeitest, und wie machst du denn einen geilen, smoothen Transition Handover zu deinem Agent?

**Speaker 2:** Okay.

**Speaker 1:** Wie ist das halt? Also, wie erkennt er das irgendwie angenehm? Ich glaube, das ist so— und da, wenn du sagst, hey, Bock auf einen anderen Use Case, könnt ihr da auch einen anderen Use Case machen.

**Speaker 1:** Ich glaube, so das Starter— oder ich finde immer so im Hackathon, also das Starter GitHub war halt so ein Starting Point, so halt einfach als Resources, hey, was ihr nutzen könnt, um irgendwie darauf aufzubauen. Aber so, hey, hey, hey, ah, irgendwie strong your opinion bitch auf irgendwas anderem Use Case.

**Speaker 1:** Honestly, don't worry. Interface Handover ist es.

**Speaker 3:** Also, es soll wirklich nur auf einen Use Case aufgebaut sein, oder soll es universell sein? Weil das ist so diese Frage, ich habe das jetzt nicht mehr—

**Speaker 2:** Ich glaube, universell ist halt insane schwierig.

**Speaker 3:** Ja, das habe ich ja— also da müsste man gefühlt so eine neue KI dafür trainieren, so ein—

**Speaker 2:** Genau, und vor allem musst du halt unglaublich viele synthetische Daten entwickeln, um das nutzen zu können.

**Speaker 3:** Ja, das ist halt— ich glaube, so wäre— also ich glaube, für mich die eine Frage ist noch, wie man Visual Data einbauen will. Das haben wir jetzt nicht explizit in dem Repo als Datensatz gegeben. Ich glaube, es ändert, kann aber sehr viel an Context Detection verändern.

**Speaker 3:** Weil klar, du hast Key Logs, die deutlich deterministischer sind, aber du hast halt Visual Data, was ja zum Beispiel sagen würde, du brauchst jetzt keine Key Logs, wenn du einfach den Kontext der E-Mail zum Beispiel siehst, was eine Aufgabe beschreibt, so, ne? Wo du natürlich extrem viele technische Fragestellungen hast über, wie real-time ist das?

**Speaker 3:** Muss irgendwie lokal laufen?

**Speaker 2:** Ja, okay.

**Speaker 3:** Ne, aber— oder muss nicht lokal laufen, aber wahrscheinlich schon, um ein bisschen schnelles. Vorher, genau.

**Speaker 2:** Von dem, was ich verstehe, ist wirklich euch am wichtigsten, einfach, wie das alles mit dem User dann am Endeffekt dann zusammengeht, weil dieser Ansatz, wie das gemacht wird, ist ja von Fall zu Fall komplett anders, so.

**Speaker 3:** Wie meinst du das?

**Speaker 2:** Also, was gemacht wird.

**Speaker 3:** Ja, was gemacht wird, also zusammengeführt. Ja, also, ich kenne so viele Prozesse, die automatisiert werden müssen, und die sind alle komplett anders, also ich—

**Speaker 2:** Genau, aber trotzdem ist ja— müssen ja nur wissen, was wir machen.

**Speaker 2:** Auch wenn die komplett anders sind, versuchen wir ja eine gleiche quasi Datenontologie.

**Speaker 3:** Trotzdem zu detekten.

**Speaker 2:** Zu der gleichen Ontologie zu beschreiben, so, ne? Also, die gleichen Venture sind wir, welche Action, also was für eine Art von Action wird hier gemacht, was ist der Kontext, und das quasi in Event Log zu beschreiben, so, ne? Und das kannst du eigentlich, egal was für einen Prozess du machst, kannst du das irgendwie in der gleichen Struktur, diesen Prozess beschreiben, sodass du dann dementsprechend auch erkennen kannst, wenn sich etwas wiederholt.

**Speaker 3:** Okay, ja. Aber finde ich prinzipiell ein spannender Ansatz, weil dann fittest du halt nicht die AI in die eine Solution rein, sondern ein bisschen dieses Bottom-Level-Setting.

**Speaker 2:** Die AI ist tatsächlich der Code. Und es ist ja wie wenn du jemanden hirest, und der tut den Onboarded, und der guckt irgendwie zu für 2 Wochen, so, und so irgendwann kann der halt alles selber machen, und kann sogar vielleicht irgendwann verbessern, was du machst, so, wenn du gut gehiret hast, ne?

**Speaker 3:** Ja, ich sehe halt den Vorteil, dass du dann nicht auf diesen einen Case getrimmt bist, sondern du kannst dann halt genauso breit agieren, weil in diesen 2 Wochen—

**Speaker 2:** Wie ein Menschen-Onboarding.

**Speaker 3:** Genau, weil in diesen 2 Wochen werden verschiedene Prozesse gemacht worden sein.

**Speaker 1:** Genau, und vor allem, weil die Modelle werden ja jede Woche, jeden Monat besser, so, und ich glaube, wie wir das jetzt schon sehen, ist halt quasi, hey, wenn du den Kontext richtig strukturierst, das heißt, du die Tool-Abfolge, so ein bisschen die Edge Cases rausgibst, und dann ist es schon auch eine Frage, hey, wie gibst du dem Agenten halt at the right time den richtigen Kontext? Und halt dann nicht das Interface. Weil die Modelle, würde ich einfach sagen, so, hey, nimmst du halt an, die Modelle werden

**Speaker 1:** besser. Ich glaube, es ist halt gut, sich halt 1, 2, 3 Use Cases, und das müssen nicht die sein, die dir vorgegeben wurden, wenn ihr sagt jetzt, hey, keine Ahnung, ich schicke immer halt auch Engineering-Focus dahin oder halt Knowledge-Trigger-Focus. Ihr nehmt die halt auf, auch nehmt einfach einen Screen Recorder mit, Loom mit halt den Screenshots, plus halt die Key Logs.

**Speaker 2:** Ja.

**Speaker 1:** Es geht halt viel mehr darum, auch halt um dieses Handover. Welchen Kontext nutzt ihr? Wenn ihr Screenshots nehmen wollt, nehmt Screenshots.

**Speaker 1:** Also, wir nehmen halt vor allem bei uns in der Pipeline quasi Key Logs und halt Screenshots immer als Fallback.

**Speaker 2:** Okay.

**Speaker 3:** Okay, und das ist auch, was ihr so von uns haben wollt, dass wir sozusagen anne— also im Sinne von, dass wir annehmen, dass wir halt so Screenshots und so reinpacken, und nicht, dass es so automatisch detektiert, wenn etwas so—

**Speaker 1:** Also, ich meine, strong your opinion, so, hey, lasst uns ja gerne mal darüber quatschen, was ihr denkt, was halt am sinnvollsten ist. Also, ich glaube halt, ich will da keine Vorgabe geben, so, hey, weil ich habe, wir haben da selber noch nicht die Antwort, so. Key Logs ist halt cheaper, obviously, so, if we can do it with Key Logs, robust, geiler.

**Speaker 1:** Screenshots is expensive, wenn du das halt als Game hast. Aber, so, wir benutzen auch teilweise Screenshots, Key Logs.

**Speaker 1:** Es kann auch nur Screenshot-basiert sein. Das ist halt die einfachste erste Iteration.

**Speaker 3:** Aber ich glaube tatsächlich, wenn ich drüber nachdenke, ist so das selber vorführen, eigentlich halt schon das, was coolste ist, so. Ich glaube, da kannst du ja jeden Use Case benehmen. Also, da kannst du ja, keine Ahnung, wie gesagt, ich glaube, das Einfachste ist, wenn du halt laufend sagst, du sollst dir, der soll dir irgendwie ein Fake ERP erstellen, wo du irgendwelche Daten eintragen musst, so, ne?

**Speaker 3:** Und du hast 4 unterschiedliche Arten von PDFs, die du dir anschaust, wo du die Daten rausfügen musst, und der checkt halt, so, was für eine PDF du gerade anguckst.

**Speaker 2:** Das ist halt auch irgendeinem anderen System oder whatever.

**Speaker 3:** Genau, und das kann ja alles Fake sein.

**Speaker 2:** Also, das ist, also, das ist, also, wenn wir so weitergehen, also, wir führen was vor und nach dem, ja, das dann.

**Speaker 3:** Genau, das wäre das, das wäre ja, das wäre ja die purest form of demoing das Solution, so, ne? Wäre so, ist. Zeigen, genau.

**Speaker 2:** Ja, passt.

**Speaker 1:** Und das ist, das ist.

**Speaker 3:** Und ich finde, aber ganz wichtig, es ist nicht nur, wir führen es vor und es macht es das selber, sondern wir fangen an.

**Speaker 2:** Und übernimmt das.

**Speaker 3:** Und dann checken wir, based on our database of processes that we have, which process we're doing, so, ne? Das ist nicht so record and automate, so, das ist was anderes, aber, ne?

**Speaker 2:** Also, ich fange erst an zu machen, der checkt, okay, wir haben das.

**Speaker 3:** Wir haben 10 Prozesse in der Datenbank, und das ist einer dieser 10 Prozesse.

**Speaker 2:** Wir gehen rein und ich nehme das hier.

**Speaker 3:** Welchen Prozess habe ich sozusagen schon in der Vergangenheit gemacht?

**Speaker 2:** Den hast du gemacht. Du hast den komplett gemappt, 10 Prozesse in der Datenbank, die weißt du, wie existieren, wie leider gemacht werden.

**Speaker 3:** Okay, passt.

**Speaker 2:** Ja, danke dir.

**Speaker 3:** Thank you.

**Speaker 2:** Danke und tschüss.

**Speaker 3:** Bis später.
