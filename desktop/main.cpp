#include "main_window.h"

#include <QApplication>
#include <QCommandLineParser>
#include <QDir>
#include <QFileInfo>

int main(int argc, char **argv)
{
    QApplication application(argc, argv);
    application.setApplicationName("Phonon Document Reader");
    QCommandLineParser parser;
    parser.setApplicationDescription("Read EPUB and PDF documents aloud offline.");
    parser.addHelpOption();
    parser.addPositionalArgument("document", "EPUB or PDF file to open", "[document]");
    parser.process(application);
    const auto arguments = parser.positionalArguments();
    if (arguments.size() > 1)
        parser.showHelp(2);

    QString path;
    if (!arguments.isEmpty()) {
        path = arguments.first();
        if (path.startsWith("~/"))
            path = QDir::home().filePath(path.mid(2));
        path = QFileInfo(path).absoluteFilePath();
    }
    MainWindow window(path);
    window.show();
    return application.exec();
}
