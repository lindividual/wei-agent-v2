#include "pch.h"

namespace winrt
{
    using namespace winrt::Windows::Foundation;
    using namespace winrt::Microsoft::UI;
    using namespace winrt::Windows::Data::Json;
    using namespace winrt::Microsoft::UI::Dispatching;
    using namespace winrt::Microsoft::UI::Xaml;
    using namespace winrt::Microsoft::UI::Xaml::Controls;
    using namespace winrt::Microsoft::UI::Xaml::Hosting;
    using namespace winrt::Microsoft::UI::Xaml::Input;
    using namespace winrt::Microsoft::UI::Xaml::Media;
}

extern "C" int32_t wei_run(void);
extern "C" int32_t deng_dirty(void);
extern "C" uint16_t *deng_ops(void);
extern "C" void deng_resize(double width, double height);
extern "C" void deng_ui_event(int32_t handler, uint16_t *payload);
extern "C" void deng_key(uint16_t *name);
extern "C" void deng_input_focused(void);
extern "C" void deng_draw_ack(int64_t seq);
extern "C" void moonbit_init(void);

namespace
{

constexpr UINT WeiWakeupMessage = WM_APP + 42;


int mb_len(const uint16_t *s)
{
    const unsigned char *base = reinterpret_cast<const unsigned char *>(s) - 8;
    uint32_t meta = 0;
    memcpy(&meta, base + 4, 4);
    return static_cast<int>(meta);
}

winrt::hstring take_mb_string(uint16_t *s)
{
    if (!s) return {};
    winrt::hstring out(reinterpret_cast<const wchar_t *>(s), static_cast<uint32_t>(mb_len(s)));
    moonbit_decref(s);
    return out;
}

uint16_t *mb_string_from_hstring(winrt::hstring const &value)
{
    uint16_t *s = moonbit_make_string_raw(static_cast<int32_t>(value.size()));
    if (!s) return nullptr;
    memcpy(s, value.data(), value.size() * sizeof(uint16_t));
    return s;
}

void send_ui_event(int32_t handler, winrt::hstring const &payload)
{
    if (uint16_t *s = mb_string_from_hstring(payload))
    {
        deng_ui_event(handler, s);
        moonbit_decref(s);
    }
}

void send_key(const wchar_t *name)
{
    if (uint16_t *s = mb_string_from_hstring(name))
    {
        deng_key(s);
        moonbit_decref(s);
    }
}

winrt::IJsonValue lookup(winrt::JsonObject const &obj, const wchar_t *name)
{
    if (!obj) return nullptr;
    return obj.TryLookup(name);
}

double number_field(winrt::JsonObject const &obj, const wchar_t *name, double fallback = 0.0)
{
    auto value = lookup(obj, name);
    return value && value.ValueType() == winrt::JsonValueType::Number ? value.GetNumber() : fallback;
}

winrt::hstring string_field(winrt::JsonObject const &obj, const wchar_t *name)
{
    auto value = lookup(obj, name);
    return value && value.ValueType() == winrt::JsonValueType::String ? value.GetString() : winrt::hstring{};
}

winrt::JsonArray array_field(winrt::JsonObject const &obj, const wchar_t *name)
{
    auto value = lookup(obj, name);
    return value && value.ValueType() == winrt::JsonValueType::Array ? value.GetArray() : nullptr;
}

winrt::JsonObject object_field(winrt::JsonObject const &obj, const wchar_t *name)
{
    auto value = lookup(obj, name);
    return value && value.ValueType() == winrt::JsonValueType::Object ? value.GetObject() : nullptr;
}

winrt::JsonObject prop_object(winrt::JsonArray const &props, const wchar_t *type)
{
    if (!props) return nullptr;
    for (auto const &value : props)
    {
        if (value.ValueType() != winrt::JsonValueType::Object) continue;
        auto obj = value.GetObject();
        if (string_field(obj, L"type") == type) return obj;
    }
    return nullptr;
}

bool has_prop(winrt::JsonArray const &props, const wchar_t *type)
{
    return prop_object(props, type) != nullptr;
}

bool bool_prop(winrt::JsonArray const &props, const wchar_t *type)
{
    auto obj = prop_object(props, type);
    if (!obj) return false;
    auto value = lookup(obj, L"value");
    return value && value.ValueType() == winrt::JsonValueType::Boolean && value.GetBoolean();
}

double number_prop(winrt::JsonArray const &props, const wchar_t *type, double fallback = 0.0)
{
    auto obj = prop_object(props, type);
    return obj ? number_field(obj, L"value", fallback) : fallback;
}

winrt::hstring string_prop(winrt::JsonArray const &props, const wchar_t *type)
{
    auto obj = prop_object(props, type);
    return obj ? string_field(obj, L"value") : winrt::hstring{};
}

winrt::Windows::UI::Color color_from_argb(int32_t argb)
{
    const uint32_t bits = static_cast<uint32_t>(argb);
    winrt::Windows::UI::Color color{};
    color.A = static_cast<uint8_t>((bits >> 24) & 0xff);
    color.R = static_cast<uint8_t>((bits >> 16) & 0xff);
    color.G = static_cast<uint8_t>((bits >> 8) & 0xff);
    color.B = static_cast<uint8_t>(bits & 0xff);
    return color;
}

winrt::SolidColorBrush brush_from_argb(int32_t argb)
{
    return winrt::SolidColorBrush(color_from_argb(argb));
}

using XamlMetadataProvider = winrt::Microsoft::UI::Xaml::XamlTypeInfo::XamlControlsXamlMetaDataProvider;
XamlMetadataProvider shared_metadata_provider{ nullptr };
class WeiXamlApp;
WeiXamlApp *active_xaml_app = nullptr;

class WeiXamlApp : public winrt::Microsoft::UI::Xaml::ApplicationT<WeiXamlApp, winrt::Microsoft::UI::Xaml::Markup::IXamlMetadataProvider>
{
public:
    WeiXamlApp()
    {
        active_xaml_app = this;
    }

    void AddWinUIResources()
    {
        auto resources = Resources();
        const winrt::hstring xaml = L"<XamlControlsResources xmlns='using:Microsoft.UI.Xaml.Controls'/>";
        auto theme = winrt::Microsoft::UI::Xaml::Markup::XamlReader::Load(xaml).as<winrt::ResourceDictionary>();
        resources.MergedDictionaries().Append(theme);
    }

    winrt::Microsoft::UI::Xaml::Markup::IXamlType GetXamlType(winrt::Windows::UI::Xaml::Interop::TypeName const &type)
    {
        return provider.GetXamlType(type);
    }

    winrt::Microsoft::UI::Xaml::Markup::IXamlType GetXamlType(winrt::hstring const &full_name)
    {
        return provider.GetXamlType(full_name);
    }

    winrt::com_array<winrt::Microsoft::UI::Xaml::Markup::XmlnsDefinition> GetXmlnsDefinitions()
    {
        return provider.GetXmlnsDefinitions();
    }

private:
    XamlMetadataProvider provider{};
};

struct MirrorNode
{
    int32_t id = 0;
    int32_t parent = 0;
    winrt::hstring kind;
    winrt::hstring key;
    winrt::hstring text;
    winrt::JsonArray props{ nullptr };
    int32_t click_handler = 0;
    int32_t input_handler = 0;
    int32_t submit_handler = 0;
    winrt::UIElement element{ nullptr };
    winrt::Panel children_panel{ nullptr };
    bool suppress_text_event = false;
    std::vector<int32_t> children;
};

struct MirrorStore
{
    winrt::Grid root{ nullptr };
    std::unordered_map<int32_t, std::shared_ptr<MirrorNode>> nodes;
    std::vector<int32_t> roots;

    std::shared_ptr<MirrorNode> node(int32_t id)
    {
        auto it = nodes.find(id);
        return it == nodes.end() ? nullptr : it->second;
    }

    void attach(std::shared_ptr<MirrorNode> const &child, int32_t parent_id, uint32_t index)
    {
        winrt::Panel panel{ nullptr };
        if (parent_id == 0)
        {
            panel = root;
        }
        else if (auto parent = node(parent_id))
        {
            panel = parent->children_panel;
        }
        if (!panel) return;
        auto children = panel.Children();
        const uint32_t at = std::min<uint32_t>(index, children.Size());
        children.InsertAt(at, child->element);
        if (auto parent = node(parent_id)) relayout(parent);
    }

    void detach(std::shared_ptr<MirrorNode> const &child)
    {
        winrt::Panel panel{ nullptr };
        if (child->parent == 0)
        {
            panel = root;
        }
        else if (auto parent = node(child->parent))
        {
            panel = parent->children_panel;
        }
        if (!panel) return;
        auto children = panel.Children();
        uint32_t index = 0;
        if (children.IndexOf(child->element, index)) children.RemoveAt(index);
        if (auto parent = node(child->parent)) relayout(parent);
    }

    void parse_events(winrt::JsonObject const &op, std::shared_ptr<MirrorNode> const &target)
    {
        target->click_handler = 0;
        target->input_handler = 0;
        target->submit_handler = 0;
        auto events = array_field(op, L"on");
        if (!events) return;
        for (auto const &value : events)
        {
            if (value.ValueType() != winrt::JsonValueType::Array) continue;
            auto pair = value.GetArray();
            if (pair.Size() < 2) continue;
            auto name = pair.GetAt(0).GetString();
            const int32_t handler = static_cast<int32_t>(pair.GetAt(1).GetNumber());
            if (name == L"click") target->click_handler = handler;
            else if (name == L"input") target->input_handler = handler;
            else if (name == L"submit") target->submit_handler = handler;
        }
    }

    void dispatch(int32_t id, int32_t which, winrt::hstring const &payload)
    {
        auto target = node(id);
        if (!target) return;
        const int32_t handler = which == 0 ? target->click_handler : which == 1 ? target->input_handler : target->submit_handler;
        if (handler) send_ui_event(handler, payload);
    }

    bool child_fills(MirrorNode const &target, bool height_axis)
    {
        if (!target.props) return false;
        for (auto const &value : target.props)
        {
            if (value.ValueType() != winrt::JsonValueType::Object) continue;
            auto prop = value.GetObject();
            const auto type = string_field(prop, L"type");
            if ((height_axis && type != L"height") || (!height_axis && type != L"width")) continue;
            auto size = object_field(prop, L"size");
            if (size && string_field(size, L"type") == L"fill") return true;
        }
        return false;
    }

    void relayout(std::shared_ptr<MirrorNode> const &parent)
    {
        if (!parent) return;
        const bool vertical = parent->kind == L"column";
        const bool horizontal = parent->kind == L"row";
        if (!vertical && !horizontal) return;
        auto grid = parent->children_panel.try_as<winrt::Grid>();
        if (!grid) return;
        if (vertical) grid.RowDefinitions().Clear();
        else grid.ColumnDefinitions().Clear();
        int32_t position = 0;
        for (int32_t cid : parent->children)
        {
            auto child = node(cid);
            if (!child || !child->element) continue;
            const bool fills = child_fills(*child, vertical);
            if (vertical)
            {
                winrt::RowDefinition def;
                def.Height(fills ? winrt::GridLengthHelper::FromValueAndType(1, winrt::GridUnitType::Star) : winrt::GridLengthHelper::Auto());
                grid.RowDefinitions().Append(def);
                winrt::Grid::SetRow(child->element.as<winrt::FrameworkElement>(), position);
            }
            else
            {
                winrt::ColumnDefinition def;
                def.Width(fills ? winrt::GridLengthHelper::FromValueAndType(1, winrt::GridUnitType::Star) : winrt::GridLengthHelper::Auto());
                grid.ColumnDefinitions().Append(def);
                winrt::Grid::SetColumn(child->element.as<winrt::FrameworkElement>(), position);
            }
            position++;
        }
    }

    std::shared_ptr<MirrorNode> create_node(winrt::JsonObject const &op)
    {
        auto result = std::make_shared<MirrorNode>();
        result->id = static_cast<int32_t>(number_field(op, L"id"));
        result->parent = static_cast<int32_t>(number_field(op, L"parent"));
        result->kind = string_field(op, L"kind");
        result->key = string_field(op, L"key");
        result->text = string_field(op, L"text");
        result->props = array_field(op, L"props");
        parse_events(op, result);

        if (result->kind == L"column" || result->kind == L"row")
        {
            // Grids with per-child auto/star tracks are the only XAML
            // containers that reproduce deng's fill semantics; StackPanel
            // measures every child with infinite space on the stack axis.
            winrt::Grid panel;
            result->element = panel;
            result->children_panel = panel;
        }
        else if (result->kind == L"overlay")
        {
            winrt::Grid panel;
            result->element = panel;
            result->children_panel = panel;
        }
        else if (result->kind == L"scroll")
        {
            winrt::ScrollViewer viewer;
            winrt::StackPanel panel;
            panel.Orientation(winrt::Orientation::Vertical);
            viewer.Content(panel);
            result->element = viewer;
            result->children_panel = panel;
        }
        else if (result->kind == L"text")
        {
            winrt::TextBlock block;
            block.TextWrapping(winrt::TextWrapping::Wrap);
            block.IsTextSelectionEnabled(true);
            block.Text(result->text);
            result->element = block;
        }
        else if (result->kind == L"button")
        {
            winrt::Button button;
            button.Content(winrt::box_value(result->text));
            const int32_t id = result->id;
            button.Click([this, id](winrt::IInspectable const &, winrt::RoutedEventArgs const &) {
                dispatch(id, 0, L"");
            });
            result->element = button;
        }
        else if (result->kind == L"text-input")
        {
            winrt::TextBox box;
            box.Text(result->text);
            box.AcceptsReturn(false);
            const int32_t id = result->id;
            box.TextChanged([this, id](winrt::IInspectable const &sender, winrt::TextChangedEventArgs const &) {
                auto current = node(id);
                if (!current || current->suppress_text_event) return;
                dispatch(id, 1, sender.as<winrt::TextBox>().Text());
            });
            box.KeyDown([this, id](winrt::IInspectable const &, winrt::KeyRoutedEventArgs const &args) {
                if (args.Key() == winrt::Windows::System::VirtualKey::Enter)
                {
                    dispatch(id, 2, L"");
                    args.Handled(true);
                }
            });
            box.GotFocus([](winrt::IInspectable const &, winrt::RoutedEventArgs const &) {
                deng_input_focused();
            });
            result->element = box;
        }
        else if (result->kind == L"spacer")
        {
            winrt::Border spacer;
            result->element = spacer;
        }
        else
        {
            winrt::Border fallback;
            winrt::TextBlock label;
            label.Text(result->text.empty() ? result->kind : result->text);
            fallback.Child(label);
            result->element = fallback;
        }

        if (result->element && result->kind != L"button")
        {
            const int32_t id = result->id;
            result->element.Tapped([this, id](winrt::IInspectable const &, winrt::TappedRoutedEventArgs const &) {
                dispatch(id, 0, L"");
            });
        }
        return result;
    }

    void apply_props(std::shared_ptr<MirrorNode> const &target)
    {
        if (!target || !target->element) return;
        auto element = target->element;
        auto framework = element.try_as<winrt::FrameworkElement>();
        auto panel = element.try_as<winrt::Panel>();
        auto control = element.try_as<winrt::Control>();
        auto border = element.try_as<winrt::Border>();
        auto text_block = element.try_as<winrt::TextBlock>();
        auto text_box = element.try_as<winrt::TextBox>();
        auto button = element.try_as<winrt::Button>();
        auto scroll = element.try_as<winrt::ScrollViewer>();
        auto stack = element.try_as<winrt::StackPanel>();

        if (auto obj = prop_object(target->props, L"gap"))
        {
            if (stack) stack.Spacing(number_field(obj, L"value"));
        }
        if (auto obj = prop_object(target->props, L"padding"))
        {
            auto thickness = winrt::ThicknessHelper::FromUniformLength(number_field(obj, L"value"));
            if (control) control.Padding(thickness);
            else if (border) border.Padding(thickness);
        }
        if (auto obj = prop_object(target->props, L"font-size"))
        {
            const double size = number_field(obj, L"value", 14);
            if (text_block) text_block.FontSize(size);
            else if (control) control.FontSize(size);
        }
        if (has_prop(target->props, L"bold"))
        {
            const bool bold = bool_prop(target->props, L"bold");
            auto weight = bold ? winrt::Windows::UI::Text::FontWeights::SemiBold() : winrt::Windows::UI::Text::FontWeights::Normal();
            if (text_block) text_block.FontWeight(weight);
            else if (control) control.FontWeight(weight);
        }
        if (auto obj = prop_object(target->props, L"color"))
        {
            auto brush = brush_from_argb(static_cast<int32_t>(number_field(obj, L"value")));
            if (text_block) text_block.Foreground(brush);
            else if (control) control.Foreground(brush);
        }
        if (auto obj = prop_object(target->props, L"background"))
        {
            auto brush = brush_from_argb(static_cast<int32_t>(number_field(obj, L"value")));
            if (panel) panel.Background(brush);
            else if (control) control.Background(brush);
            else if (border) border.Background(brush);
        }
        if (framework)
        {
            if (auto obj = prop_object(target->props, L"width"))
            {
                auto size = object_field(obj, L"size");
                auto type = string_field(size, L"type");
                if (type == L"px") framework.Width(number_field(size, L"value"));
                else if (type == L"fill") framework.HorizontalAlignment(winrt::HorizontalAlignment::Stretch);
                else framework.ClearValue(winrt::FrameworkElement::WidthProperty());
            }
            if (auto obj = prop_object(target->props, L"height"))
            {
                auto size = object_field(obj, L"size");
                auto type = string_field(size, L"type");
                if (type == L"px") framework.Height(number_field(size, L"value"));
                else if (type == L"fill") framework.VerticalAlignment(winrt::VerticalAlignment::Stretch);
                else framework.ClearValue(winrt::FrameworkElement::HeightProperty());
            }
        }

        if (text_block) text_block.Text(target->text);
        if (button) button.Content(winrt::box_value(target->text));
        if (text_box)
        {
            const auto placeholder = string_prop(target->props, L"placeholder");
            if (!placeholder.empty()) text_box.PlaceholderText(placeholder);
            const auto value = string_prop(target->props, L"value");
            const auto desired = value.empty() ? target->text : value;
            if (text_box.Text() != desired)
            {
                target->suppress_text_event = true;
                text_box.Text(desired);
                target->suppress_text_event = false;
            }
            if (bool_prop(target->props, L"focused"))
            {
                text_box.Focus(winrt::FocusState::Programmatic);
            }
        }
        if (scroll && bool_prop(target->props, L"anchor-bottom"))
        {
            scroll.UpdateLayout();
            scroll.ChangeView(nullptr, scroll.ScrollableHeight(), nullptr);
        }
    }

    void remove_subtree(int32_t id)
    {
        auto target = node(id);
        if (!target) return;
        for (int32_t child : target->children) remove_subtree(child);
        nodes.erase(id);
    }

    int64_t apply(winrt::hstring const &json)
    {
        winrt::JsonObject document;
        if (!winrt::JsonObject::TryParse(json, document)) return 0;
        auto ops = array_field(document, L"ops");
        if (!ops) return 0;
        for (auto const &value : ops)
        {
            if (value.ValueType() != winrt::JsonValueType::Object) continue;
            auto op = value.GetObject();
            auto op_name = string_field(op, L"op");
            const int32_t id = static_cast<int32_t>(number_field(op, L"id"));
            if (op_name == L"create")
            {
                auto created = create_node(op);
                nodes[id] = created;
                const int32_t parent = static_cast<int32_t>(number_field(op, L"parent"));
                if (auto parent_node = node(parent))
                {
                    const auto index = static_cast<size_t>(number_field(op, L"index"));
                    if (index <= parent_node->children.size()) parent_node->children.insert(parent_node->children.begin() + index, id);
                }
                else if (parent == 0)
                {
                    const auto index = static_cast<size_t>(number_field(op, L"index"));
                    if (index <= roots.size()) roots.insert(roots.begin() + index, id);
                }
                attach(created, parent, static_cast<uint32_t>(number_field(op, L"index")));
                apply_props(created);
            }
            else if (op_name == L"update")
            {
                if (auto target = node(id))
                {
                    target->props = array_field(op, L"props");
                    target->text = string_field(op, L"text");
                    parse_events(op, target);
                    apply_props(target);
                    relayout(node(target->parent));
                }
            }
            else if (op_name == L"remove")
            {
                if (auto target = node(id))
                {
                    detach(target);
                    if (auto parent = node(target->parent))
                    {
                        auto &children = parent->children;
                        children.erase(std::remove(children.begin(), children.end(), id), children.end());
                    }
                    else
                    {
                        roots.erase(std::remove(roots.begin(), roots.end(), id), roots.end());
                    }
                    remove_subtree(id);
                }
            }
        }
        return static_cast<int64_t>(number_field(document, L"seq"));
    }
};

struct ShellState
{
    HWND hwnd = nullptr;
    winrt::IInspectable app{ nullptr };
    winrt::DispatcherQueueController dispatcher{ nullptr };
    winrt::DesktopWindowXamlSource island{ nullptr };
    winrt::WindowsXamlManager xaml_manager{ nullptr };
    MirrorStore store;
    int width = 520;
    int height = 680;
    bool closing = false;
};

ShellState shell;

void pull_semantic_ops()
{
    if (!shell.store.root || deng_dirty() == 0) return;
    uint16_t *raw = deng_ops();
    const winrt::hstring json = take_mb_string(raw);
    const int64_t seq = shell.store.apply(json);
    shell.store.root.UpdateLayout();
    if (seq > 0) deng_draw_ack(seq);
}

void layout_island(int width, int height)
{
    shell.width = width;
    shell.height = height;
    if (!shell.island) return;
    winrt::Windows::Graphics::RectInt32 rect{ 0, 0, width, height };
    shell.island.SiteBridge().MoveAndResize(rect);
}

LRESULT CALLBACK WeiWndProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    switch (message)
    {
    case WM_CREATE:
    {
        shell.island = winrt::DesktopWindowXamlSource{};
        shell.island.Initialize(winrt::GetWindowIdFromWindow(hwnd));
        const HWND island_window = winrt::GetWindowFromWindowId(shell.island.SiteBridge().WindowId());
        SetWindowLong(island_window, GWL_STYLE, WS_TABSTOP | WS_CHILD | WS_VISIBLE);
        shell.island.Content(shell.store.root);
        RECT client{};
        GetClientRect(hwnd, &client);
        layout_island(client.right - client.left, client.bottom - client.top);
        return 0;
    }
    case WM_SIZE:
    {
        const int width = static_cast<int>(LOWORD(lparam));
        const int height = static_cast<int>(HIWORD(lparam));
        layout_island(width, height);
        deng_resize(static_cast<double>(width), static_cast<double>(height));
        return 0;
    }
    case WM_SETFOCUS:
    {
        if (shell.island)
        {
            winrt::XamlSourceFocusNavigationRequest request{ winrt::XamlSourceFocusNavigationReason::First };
            shell.island.NavigateFocus(request);
        }
        return 0;
    }
    case WM_DESTROY:
        shell.closing = true;
        PostQuitMessage(0);
        return 0;
    default:
        return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

bool global_key_message(MSG const &msg)
{
    if (msg.message != WM_KEYDOWN) return false;
    if (msg.wParam == VK_ESCAPE)
    {
        send_key(L"escape");
        return true;
    }
    if (msg.wParam == 'K' && (GetKeyState(VK_CONTROL) & 0x8000) != 0)
    {
        send_key(L"cmd+k");
        return true;
    }
    return false;
}

void dispatch_message(MSG &msg)
{
    if (global_key_message(msg)) return;
    if (::ContentPreTranslateMessage(&msg)) return;
    TranslateMessage(&msg);
    DispatchMessageW(&msg);
}

} // namespace

extern "C" int32_t wei_shell_init(void)
{
    const wchar_t *stage = L"init_apartment";
    try
    {
        winrt::init_apartment(winrt::apartment_type::single_threaded);
        stage = L"dispatcher";
        shell.dispatcher = winrt::DispatcherQueueController::CreateOnCurrentThread();
        stage = L"application";
        auto application = winrt::make<WeiXamlApp>();
        stage = L"xaml_manager";
        shell.xaml_manager = winrt::WindowsXamlManager::InitializeForCurrentThread();
        stage = L"xaml_resources";
        active_xaml_app->AddWinUIResources();
        shell.app = application;

        shell.store.root = winrt::Grid{};
        shell.store.root.Background(winrt::SolidColorBrush(winrt::Windows::UI::Colors::White()));

        WNDCLASSW wc{};
        wc.lpfnWndProc = WeiWndProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
        wc.lpszClassName = L"WeiWindowsShell";
        winrt::check_bool(RegisterClassW(&wc) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS);

        shell.hwnd = CreateWindowExW(
            0,
            wc.lpszClassName,
            L"Wei",
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            shell.width,
            shell.height,
            nullptr,
            nullptr,
            wc.hInstance,
            nullptr);
        winrt::check_bool(shell.hwnd != nullptr);
        ShowWindow(shell.hwnd, SW_SHOW);
        UpdateWindow(shell.hwnd);
        SetForegroundWindow(shell.hwnd);
        return 0;
    }
    catch (winrt::hresult_error const &error)
    {
        const winrt::hstring message = error.message();
        wchar_t buffer[512];
        swprintf_s(buffer, L"Windows shell init failed during %s (0x%08x): %s", stage, static_cast<unsigned>(error.code().value), message.c_str());
        char narrow[1024];
        WideCharToMultiByte(CP_UTF8, 0, buffer, -1, narrow, sizeof(narrow), nullptr, nullptr);
        MessageBoxW(nullptr, buffer, L"Wei", MB_OK | MB_ICONERROR);
        return 1;
    }
}

extern "C" int32_t wei_shell_poll(int32_t timeout_ms)
{
    const int32_t capped = timeout_ms >= 0 ? std::min(timeout_ms, 20) : 20;
    const uint64_t deadline = GetTickCount64() + static_cast<uint32_t>(capped);
    for (;;)
    {
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE))
        {
            if (msg.message == WM_QUIT)
            {
                shell.closing = true;
            }
            else
            {
                dispatch_message(msg);
            }
        }
        pull_semantic_ops();
        const uint64_t now = GetTickCount64();
        if (shell.closing || now >= deadline) break;
        const DWORD remaining = static_cast<DWORD>(deadline - now);
        const DWORD wait = MsgWaitForMultipleObjectsEx(0, nullptr, remaining, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
        if (wait == WAIT_TIMEOUT || wait == WAIT_FAILED) break;
    }
    return 0;
}

extern "C" void wei_shell_wakeup(void)
{
    if (shell.hwnd) PostMessageW(shell.hwnd, WeiWakeupMessage, 0, 0);
}

extern "C" void wei_shell_terminate(void)
{
}

extern "C" uint16_t *wei_shell_perf_json(void)
{
    uint16_t *s = moonbit_make_string_raw(2);
    s[0] = static_cast<uint16_t>(L'{');
    s[1] = static_cast<uint16_t>(L'}');
    return s;
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, LPWSTR, int)
{
    moonbit_init();
    return wei_run();
}
