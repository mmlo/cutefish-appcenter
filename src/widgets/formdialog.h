// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <functional>
#include <memory>
#include <string>

namespace cutefish::ui {
class ColumnLayout;
class DialogWindow;
class RowLayout;
class Window;
}

namespace appcenter {

class FormDialog
{
public:
    FormDialog(cutefish::ui::Window& parent, std::string title, double width);
    virtual ~FormDialog();

    FormDialog(const FormDialog&) = delete;
    FormDialog& operator=(const FormDialog&) = delete;

    cutefish::ui::Window* window() const;
    cutefish::ui::ColumnLayout* content() const { return m_content; }
    void setTitle(std::string title);
    cutefish::ui::RowLayout* addButtonRow();
    void setFixedHeight(double height);

    void show();
    void requestClose();
    void close();
    bool isOpen() const { return window() != nullptr; }

    std::function<bool()> canClose;
    std::function<void()> onShown;
    std::function<void()> onClosed;

private:
    std::unique_ptr<cutefish::ui::DialogWindow> m_dialog;
    cutefish::ui::ColumnLayout* m_content;
};

} // namespace appcenter
