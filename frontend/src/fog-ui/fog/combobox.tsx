// fog's comboboxes: choosing from more things than a <select> can scroll
// through, on shadcn's command (cmdk) list and popover. Owned by fog-ui, not
// upstream. Two shapes, one list:
//
// - Combobox / MultiCombobox: a button that opens a searchable list (shadcn's
//   combobox recipe). For picking a known thing: an account, a person, tags.
// - Autocomplete / ChipInput: a text field with the matches under it. For
//   type-ahead where the text matters: a server search, free text, a field
//   in a form that reads as a field.
//
// All four narrow the options themselves by label, hint and keywords, or,
// given onQueryChange, leave it to the caller (a server search) and show
// whatever options it hands back. Arrows walk the list, Enter chooses,
// Escape closes the list and only the list, so a dialog around it stays.
//
// cmdk only draws the list. The keys are handled here, on a plain input,
// and only the ones that mean something to the list: the arrows, a plain
// Enter, Tab where asked, Escape while open. Everything else (⌘↵ to send,
// Enter to submit when nothing is highlighted, Escape with the list shut)
// goes on as if the combobox weren't there. Left to cmdk, Enter was taken
// with any modifier, and its highlight reset on its own schedule.
import * as React from "react"
import { useLayoutEffect, useMemo, useRef, useState, type ReactNode } from "react"
import { CheckIcon, ChevronsUpDownIcon, LoaderCircleIcon, PlusIcon, SearchIcon, XIcon } from "lucide-react"
import { cn } from "cn"
import { Command, CommandEmpty, CommandGroup, CommandItem, CommandList } from "@/fog-ui/ui/command"
import { Popover, PopoverAnchor, PopoverContent, PopoverTrigger } from "@/fog-ui/ui/popover"

export interface ComboboxOption {
  value: string
  label: string
  /** A quieter word beside the label: what kind of thing, a count, a year. */
  hint?: string
  /** More words it can be found by (an alias, an email). */
  keywords?: string[]
  disabled?: boolean
  /** Options with the same group are listed under it as a heading. */
  group?: string
}

/** A "Create …" row at the end of the list, offered for what was typed. */
export interface ComboboxCreate {
  /** What the row says, e.g. (q) => `Create “${q}”`. */
  label: (query: string) => ReactNode
  /** Return false to refuse it (not an address yet): a ChipInput then keeps the text to fix. */
  onCreate: (query: string) => void | boolean
}

interface ListProps {
  options: readonly ComboboxOption[]
  /** Called with what was typed; the caller narrows (or fetches) the options. */
  onQueryChange?: (query: string) => void
  loading?: boolean
  /** Said when something was typed and nothing matches. */
  emptyText?: ReactNode
  /** Said in the list before anything is typed, when there's nothing to list ("Loading tags…"). */
  prompt?: ReactNode
  create?: ComboboxCreate
  /** How an option is drawn in the list; the label and hint by default. */
  renderOption?: (option: ComboboxOption) => ReactNode
  /** List at most this many matches; the rest are a few letters away. */
  limit?: number
  /** For the floating list, e.g. a z-index above the app's dialogs. */
  contentClassName?: string
}

// ---------------------------------------------------------------- the list

// Match by what a person can see (label, hint, keywords), never the value,
// which is usually an id. Plain substring, case-insensitive.
const words = (o: ComboboxOption) => [o.label, ...(o.hint ? [o.hint] : []), ...(o.keywords ?? [])]
function matches(o: ComboboxOption, text: string) {
  const q = text.trim().toLowerCase()
  return !q || words(o).join(" ").toLowerCase().includes(q)
}

function narrow(options: readonly ComboboxOption[], text: string, server: boolean, limit?: number) {
  const all = server ? options : options.filter((o) => matches(o, text))
  return { shown: limit ? all.slice(0, limit) : all, more: limit ? Math.max(0, all.length - limit) : 0 }
}

const CREATE = "\u0000create"
const NONE = "\u0000none"
const exactly = (options: readonly ComboboxOption[], q: string) =>
  options.some((o) => o.label.trim().toLowerCase() === q.trim().toLowerCase())

/**
 * What the list shows and which row is highlighted. The highlight is held
 * here: on the first row after every change of text (or none, without
 * `auto`, until an arrow is pressed), moved by the arrows and the pointer,
 * and never left on a row that a new set of options took away.
 */
function useList({
  options,
  text,
  server,
  limit,
  create,
  auto,
}: {
  options: readonly ComboboxOption[]
  text: string
  server: boolean
  limit?: number
  create?: ComboboxCreate
  auto: boolean
}) {
  const { shown, more } = narrow(options, text, server, limit)
  const offerCreate = !!create && !!text.trim() && !exactly(options, text)
  const rows = [...shown.filter((o) => !o.disabled).map((o) => o.value), ...(offerCreate ? [CREATE] : [])]
  const [picked, setPicked] = useState("")
  const highlighted = rows.includes(picked) ? picked : auto ? (rows[0] ?? "") : ""
  const move = (step: 1 | -1) => {
    if (rows.length === 0) return
    const at = rows.indexOf(highlighted)
    const next = at < 0 ? (step > 0 ? 0 : rows.length - 1) : (at + step + rows.length) % rows.length
    setPicked(rows[next] ?? "")
  }
  return { shown, more, offerCreate, highlighted, setHighlighted: setPicked, reset: () => setPicked(""), move }
}

type ListState = ReturnType<typeof useList>

function Hint({ children }: { children?: string }) {
  return children ? <span className="ml-auto pl-2 text-xs text-muted-foreground">{children}</span> : null
}

function List({
  list,
  text,
  loading,
  emptyText = "Nothing by that name.",
  prompt,
  create,
  renderOption,
  isSelected,
  checks,
  onPick,
  onCreate,
  listId,
  footer,
  fieldRef,
}: {
  /** The field that types into this list: told which listbox it controls and which row is highlighted. */
  fieldRef: React.RefObject<HTMLInputElement | null>
  list: ListState
  text: string
  loading?: boolean
  emptyText?: ReactNode
  prompt?: ReactNode
  create?: ComboboxCreate
  renderOption?: (option: ComboboxOption) => ReactNode
  isSelected: (value: string) => boolean
  checks: boolean
  onPick: (option: ComboboxOption) => void
  onCreate: (text: string) => void
  listId: string
  footer?: ReactNode
}) {
  const q = text.trim()
  // cmdk names its listbox and rows itself, so after each render the list
  // tells the field their ids (and keeps the highlighted row in view). It
  // runs here, not in the field, because the list mounts a render later.
  const { highlighted } = list
  useLayoutEffect(() => {
    const field = fieldRef.current
    const container = document.getElementById(listId)
    if (!field || !container) return
    const listbox = container.querySelector("[cmdk-list]")
    if (listbox?.id) field.setAttribute("aria-controls", listbox.id)
    // Compared, not built into a selector: values are ids of any shape.
    const row = highlighted ? [...container.querySelectorAll("[cmdk-item]")].find((el) => el.getAttribute("data-value") === highlighted) : null
    if (row?.id) {
      field.setAttribute("aria-activedescendant", row.id)
      row.scrollIntoView({ block: "nearest" })
    } else field.removeAttribute("aria-activedescendant")
  })
  useLayoutEffect(() => {
    const field = fieldRef.current
    return () => {
      field?.removeAttribute("aria-controls")
      field?.removeAttribute("aria-activedescendant")
    }
  }, [fieldRef])
  const groups = useMemo(() => {
    const out = new Map<string, ComboboxOption[]>()
    for (const o of list.shown) out.set(o.group ?? "", [...(out.get(o.group ?? "") ?? []), o])
    return [...out]
  }, [list.shown])
  return (
    // cmdk draws the rows and moves the highlight with the pointer; the
    // keys never reach it (they're handled on the field). Its value is ours.
    // "No row" is a value no row has: given "", cmdk highlights the first row
    // itself, which a search box (Enter searches) mustn't.
    <Command
      id={listId}
      shouldFilter={false}
      value={list.highlighted || NONE}
      onValueChange={(v) => list.setHighlighted(v === NONE ? "" : v)}
      className="bg-transparent"
    >
      <CommandList>
        {!loading && !q && list.shown.length === 0 && prompt && <div className="px-3 py-2 text-sm text-muted-foreground">{prompt}</div>}
        {loading ? (
          <div role="status" className="flex items-center justify-center gap-2 py-6 text-sm text-muted-foreground">
            <LoaderCircleIcon className="size-4 animate-spin" /> Looking…
          </div>
        ) : (
          q && !list.offerCreate && <CommandEmpty>{emptyText}</CommandEmpty>
        )}
        {!loading &&
          groups.map(([heading, items]) => (
            <CommandGroup key={heading} heading={heading || undefined}>
              {items.map((o) => (
                <CommandItem
                  key={o.value}
                  value={o.value}
                  disabled={o.disabled}
                  onSelect={() => onPick(o)}
                  data-checked={isSelected(o.value) || undefined}
                >
                  {checks && <CheckIcon className={cn("size-4", isSelected(o.value) ? "opacity-100" : "opacity-0")} />}
                  {renderOption ? (
                    renderOption(o)
                  ) : (
                    <>
                      <span className="min-w-0 truncate">{o.label}</span>
                      <Hint>{o.hint}</Hint>
                    </>
                  )}
                </CommandItem>
              ))}
            </CommandGroup>
          ))}
        {!loading && list.more > 0 && (
          <div className="px-3 py-1.5 text-xs text-muted-foreground">
            {list.more} more: keep typing to find {list.more === 1 ? "it" : "them"}.
          </div>
        )}
        {create && list.offerCreate && (
          <CommandGroup>
            <CommandItem value={CREATE} onSelect={() => onCreate(q)}>
              <PlusIcon className="size-4" />
              {create.label(q)}
            </CommandItem>
          </CommandGroup>
        )}
      </CommandList>
      {footer && <div className="border-t px-3 py-2 text-xs text-muted-foreground">{footer}</div>}
    </Command>
  )
}

// The text box every shape types into: a plain input that says what the
// list is doing (expanded, which list, which row), keeps the highlighted
// row in view, and handles only the keys the list needs.
function SearchField({
  open,
  rows: list,
  fieldRef,
  onOpen,
  onClose,
  onChoose,
  onKeyDown,
  ...props
}: Omit<React.ComponentProps<"input">, "ref"> & {
  open: boolean
  rows: ListState
  fieldRef: React.RefObject<HTMLInputElement | null>
  onOpen: () => void
  onClose: () => void
  /** Enter (or Tab, where the shape asks) on the highlighted row. */
  onChoose: (value: string) => void
}) {
  const { highlighted } = list
  return (
    <input
      ref={fieldRef}
      type="text"
      role="combobox"
      aria-autocomplete="list"
      aria-expanded={open}
      autoComplete="off"
      spellCheck={false}
      {...props}
      onKeyDown={(e) => {
        if (e.key === "Escape" && open) {
          // Close the list, not the dialog or pane around it. (Radix has
          // already marked this Escape handled, to leave it to the field.)
          e.preventDefault()
          e.stopPropagation()
          onClose()
          return
        }
        onKeyDown?.(e)
        if (e.defaultPrevented || e.nativeEvent.isComposing) return
        const plain = !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey
        if (e.key === "ArrowDown" || e.key === "ArrowUp") {
          if (e.altKey || e.metaKey) return
          e.preventDefault()
          if (!open) onOpen()
          else list.move(e.key === "ArrowDown" ? 1 : -1)
        } else if (e.key === "Enter" && plain && open && highlighted) {
          // Choosing is not submitting the form around it.
          e.preventDefault()
          onChoose(highlighted)
        }
      }}
    />
  )
}

// ---------------------------------------------------------------- button

interface PickerProps extends ListProps {
  placeholder?: ReactNode
  searchPlaceholder?: string
  /** Under the list: a note, a Retry. */
  footer?: ReactNode
  /** The app's own button (an icon, a chip) in place of the default; it gets the combobox role and state. */
  trigger?: React.ReactElement
  disabled?: boolean
  id?: string
  "aria-label"?: string
  className?: string
  /**
   * When the list closes, focus goes back to the button. Prevent the event
   * to put it somewhere else (an editor the choice applies to).
   */
  onCloseAutoFocus?: (event: Event) => void
  /** Told when the list opens and closes (to fetch its options on first open). */
  onOpenChange?: (open: boolean) => void
}

const TRIGGER =
  "flex h-9 w-full min-w-0 items-center justify-between gap-2 rounded-md border border-input bg-transparent px-3 py-1 text-left text-sm shadow-xs outline-none focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-50 aria-expanded:border-ring"

function Picker({
  props,
  label,
  multi,
  isSelected,
  onPick,
}: {
  props: PickerProps
  label: ReactNode
  multi: boolean
  isSelected: (value: string) => boolean
  onPick: (option: ComboboxOption, close: () => void) => void
}) {
  const {
    options,
    onQueryChange,
    loading,
    emptyText,
    prompt,
    create,
    renderOption,
    limit,
    contentClassName,
    searchPlaceholder = "Search…",
    footer,
    trigger,
    disabled,
    id,
    "aria-label": ariaLabel,
    className,
    onCloseAutoFocus,
    onOpenChange,
  } = props
  const listId = React.useId()
  const field = useRef<HTMLInputElement>(null)
  const [open, setOpenState] = useState(false)
  const [query, setQueryState] = useState("")
  const list = useList({ options, text: query, server: !!onQueryChange, limit, create, auto: true })
  const setQuery = (q: string) => {
    setQueryState(q)
    list.reset()
    onQueryChange?.(q)
  }
  const setOpen = (next: boolean) => {
    setOpenState(next)
    onOpenChange?.(next)
    if (!next && query) setQuery("")
  }
  const close = () => setOpen(false)
  const choose = (value: string) => {
    if (value === CREATE) {
      create?.onCreate(query.trim())
      if (multi) setQuery("")
      else close()
      return
    }
    const option = list.shown.find((o) => o.value === value)
    if (option) onPick(option, close)
  }
  return (
    <Popover open={open} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        {trigger ? (
          React.cloneElement(trigger as React.ReactElement<Record<string, unknown>>, {
            role: "combobox",
            "aria-expanded": open,
            disabled,
            ...(ariaLabel ? { "aria-label": ariaLabel } : {}),
          })
        ) : (
          <button
            type="button"
            id={id}
            role="combobox"
            aria-expanded={open}
            aria-label={ariaLabel}
            disabled={disabled}
            data-slot="combobox-trigger"
            className={cn(TRIGGER, multi && "h-auto min-h-9", className)}
          >
            {label}
            <ChevronsUpDownIcon className="size-4 shrink-0 opacity-50" />
          </button>
        )}
      </PopoverTrigger>
      <PopoverContent
        align="start"
        className={cn("w-(--radix-popover-trigger-width) min-w-56 p-0", contentClassName)}
        onCloseAutoFocus={onCloseAutoFocus}
        // A press on a row keeps focus in the search field, so typing goes on.
        onMouseDown={(e) => {
          if (!(e.target instanceof HTMLInputElement)) e.preventDefault()
        }}
      >
        <div data-slot="command-input-wrapper" className="flex h-9 items-center gap-2 border-b px-3">
          <SearchIcon className="size-4 shrink-0 opacity-50" />
          <SearchField
            fieldRef={field}
            open
            rows={list}
            aria-label={searchPlaceholder}
            placeholder={searchPlaceholder}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onOpen={() => {}}
            onClose={close}
            onChoose={choose}
            className="flex h-10 w-full rounded-md bg-transparent py-3 text-sm outline-hidden placeholder:text-muted-foreground"
          />
        </div>
        <List
          list={list}
          text={query}
          loading={loading}
          emptyText={emptyText}
          prompt={prompt}
          create={create}
          renderOption={renderOption}
          isSelected={isSelected}
          checks
          onPick={(o) => onPick(o, close)}
          onCreate={() => choose(CREATE)}
          listId={listId}
          footer={footer}
          fieldRef={field}
        />
      </PopoverContent>
    </Popover>
  )
}

/** One of many, from a button that opens a searchable list. */
function Combobox({
  value,
  onChange,
  placeholder = "Choose…",
  clearable = false,
  ...props
}: PickerProps & {
  value: string | null
  onChange: (value: string | null, option: ComboboxOption | null) => void
  /** Choosing the chosen option again lets go of it. */
  clearable?: boolean
}) {
  const chosen = props.options.find((o) => o.value === value) ?? null
  // Kept while a server search replaces the options with ones that don't
  // include it, so the button still says what was chosen.
  const [kept, setKept] = useState<ComboboxOption | null>(chosen)
  if (chosen && kept?.value !== chosen.value) setKept(chosen)
  const shown = chosen ?? (kept && kept.value === value ? kept : null)
  return (
    <Picker
      props={props}
      multi={false}
      label={<span className={cn("min-w-0 truncate", !shown && "text-muted-foreground")}>{shown ? shown.label : placeholder}</span>}
      isSelected={(v) => v === value}
      onPick={(o, close) => {
        const again = o.value === value && clearable
        onChange(again ? null : o.value, again ? null : o)
        close()
      }}
    />
  )
}

// The chosen in a multi-picker are named from the options, or, once a server
// search has moved on to other options, from when they were picked.
function useLabels(options: readonly ComboboxOption[]) {
  const [picked, setPicked] = useState<ReadonlyMap<string, ComboboxOption>>(new Map())
  const labelOf = (v: string) => options.find((o) => o.value === v) ?? picked.get(v) ?? { value: v, label: v }
  const remember = (o: ComboboxOption) => setPicked((m) => new Map(m).set(o.value, o))
  return { labelOf, remember }
}

/** Several of many, from a button; the list stays open while you tick. */
function MultiCombobox({
  values,
  onChange,
  placeholder = "Choose…",
  summary,
  ...props
}: PickerProps & {
  values: readonly string[]
  onChange: (values: string[]) => void
  /** What the button says for the chosen; their labels by default. */
  summary?: (chosen: ComboboxOption[]) => ReactNode
}) {
  const { labelOf, remember } = useLabels(props.options)
  const chosen = values.map(labelOf)
  return (
    <Picker
      props={props}
      multi
      label={
        <span className={cn("min-w-0 truncate", chosen.length === 0 && "text-muted-foreground")}>
          {chosen.length === 0 ? placeholder : summary ? summary(chosen) : chosen.map((o) => o.label).join(", ")}
        </span>
      }
      isSelected={(v) => values.includes(v)}
      onPick={(o) => {
        remember(o)
        onChange(values.includes(o.value) ? values.filter((x) => x !== o.value) : [...values, o.value])
      }}
    />
  )
}

// ---------------------------------------------------------------- field

interface FieldProps extends ListProps {
  placeholder?: string
  disabled?: boolean
  /** For a <label htmlFor>; or name it with aria-label. */
  id?: string
  "aria-label"?: string
  "aria-describedby"?: string
  "aria-invalid"?: boolean
  className?: string
  autoFocus?: boolean
  /** The field itself, to focus it from a shortcut. */
  inputRef?: React.RefObject<HTMLInputElement | null>
}

const FIELD =
  "flex h-9 w-full min-w-0 rounded-md border border-input bg-transparent px-3 py-1 text-sm shadow-xs outline-none placeholder:text-muted-foreground focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring/50 disabled:cursor-not-allowed disabled:opacity-50"

// The list floats under the field without taking focus from it.
function FieldList({
  open,
  onOpenChange,
  anchor,
  contentClassName,
  children,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  anchor: ReactNode
  contentClassName?: string
  children: ReactNode
}) {
  return (
    <Popover open={open} onOpenChange={onOpenChange}>
      <PopoverAnchor asChild>{anchor}</PopoverAnchor>
      <PopoverContent
        align="start"
        sideOffset={4}
        className={cn("w-(--radix-popover-trigger-width) min-w-56 p-0", contentClassName)}
        onOpenAutoFocus={(e) => e.preventDefault()}
        onCloseAutoFocus={(e) => e.preventDefault()}
        // Escape is the field's: it closes the list and stops there. Left to
        // Radix, which hears it first, the list would already be shut when the
        // field saw the key, and the key would go on to whatever is around it.
        onEscapeKeyDown={(e) => e.preventDefault()}
        // A press on the list mustn't take focus from the field.
        onMouseDown={(e) => e.preventDefault()}
        // A press in the field itself isn't "outside".
        onInteractOutside={(e) => {
          if (e.target instanceof Element && e.target.closest("[data-fog-combobox-field]")) e.preventDefault()
        }}
      >
        {children}
      </PopoverContent>
    </Popover>
  )
}

/**
 * One of many, found by typing in a text field. Choosing puts the label in
 * the field and calls onChange; typing again, or the ✕ with `clearable`,
 * lets go of the choice (onChange(null)).
 *
 * With `freeText` (a value that may not be an option), what's typed is kept
 * as typed and reported through onQueryChange. Pass `text` to hold the
 * field's text yourself. The first match is highlighted as you type, so
 * Enter takes it; a search box sets `autoHighlight={false}`, so nothing is
 * until an arrow is pressed and Enter calls onSubmit with the text (or, with
 * no onSubmit, submits the form). `acceptOnTab` lets Tab take the
 * highlighted row.
 */
function Autocomplete({
  options,
  value,
  onChange,
  text: heldText,
  onQueryChange,
  onSubmit,
  freeText = false,
  autoHighlight = true,
  acceptOnTab = false,
  clearable = false,
  loading,
  emptyText,
  prompt,
  create,
  renderOption,
  limit,
  placeholder,
  disabled,
  id,
  "aria-label": ariaLabel,
  "aria-describedby": describedBy,
  "aria-invalid": invalid,
  className,
  contentClassName,
  autoFocus,
  inputRef,
}: FieldProps & {
  value: string | null
  onChange: (value: string | null, option: ComboboxOption | null) => void
  /** The field's text, held by the caller; onQueryChange reports every change to it. */
  text?: string
  freeText?: boolean
  autoHighlight?: boolean
  acceptOnTab?: boolean
  clearable?: boolean
  onSubmit?: (text: string) => void
}) {
  const listId = React.useId()
  const own = useRef<HTMLInputElement>(null)
  const field = inputRef ?? own
  const chosen = options.find((o) => o.value === value) ?? null
  const [ownText, setOwnText] = useState(heldText ?? chosen?.label ?? "")
  const text = heldText ?? ownText
  const [open, setOpen] = useState(false)
  // A choice made elsewhere (a reset, a prefill) shows in the field.
  const [seen, setSeen] = useState(value)
  if (seen !== value) {
    setSeen(value)
    if (chosen) setOwnText(chosen.label)
    else if (value === null && !freeText) setOwnText("")
  }
  const query = chosen && text === chosen.label ? "" : text
  const list = useList({ options, text: query, server: !!onQueryChange, limit, create, auto: autoHighlight })
  const type = (t: string) => {
    setOwnText(t)
    setOpen(true)
    list.reset()
    onQueryChange?.(t)
    if (value !== null && !freeText) {
      // Letting go of the choice is ours, not a reset from outside.
      setSeen(null)
      onChange(null, null)
    }
  }
  const pick = (o: ComboboxOption) => {
    setOwnText(o.label)
    setOpen(false)
    // A caller holding the text is told it's now the chosen label.
    onQueryChange?.(freeText || heldText !== undefined ? o.label : "")
    if (!freeText) setSeen(o.value)
    onChange(o.value, o)
  }
  const choose = (v: string) => {
    if (v === CREATE) {
      create?.onCreate(query.trim())
      setOpen(false)
      return
    }
    const option = list.shown.find((o) => o.value === v)
    if (option) pick(option)
  }
  // Typed text with no match says so, except in a free-text field, where an
  // empty list just means "search for what you typed".
  const hasRows = loading || list.shown.length > 0 || (!!query.trim() && (!freeText || list.offerCreate)) || (!query.trim() && !!prompt)
  const showing = open && hasRows
  return (
    <FieldList
      open={showing}
      onOpenChange={setOpen}
      contentClassName={contentClassName}
      anchor={
        <div data-fog-combobox-field className="relative w-full">
          <SearchField
            fieldRef={field}
            open={showing}
            rows={list}
            id={id}
            aria-label={ariaLabel}
            aria-describedby={describedBy}
            aria-invalid={invalid}
            placeholder={placeholder}
            disabled={disabled}
            autoFocus={autoFocus}
            value={text}
            onChange={(e) => type(e.target.value)}
            onFocus={(e) => {
              // With something chosen, typing replaces it.
              if (chosen && !freeText) e.target.select()
              setOpen(true)
            }}
            onClick={() => setOpen(true)}
            onOpen={() => setOpen(true)}
            onClose={() => setOpen(false)}
            onChoose={choose}
            onKeyDown={(e) => {
              if (e.key === "Tab" && acceptOnTab && !e.shiftKey && showing && list.highlighted) {
                e.preventDefault()
                choose(list.highlighted)
              } else if (e.key === "Enter" && onSubmit && !e.metaKey && !e.ctrlKey && !e.altKey && !(showing && list.highlighted)) {
                e.preventDefault()
                setOpen(false)
                onSubmit(text)
              }
            }}
            className={cn(FIELD, clearable && chosen && "pr-9", className)}
          />
          {clearable && chosen && !disabled && (
            <button
              type="button"
              aria-label={`Clear ${ariaLabel ?? "the choice"}`}
              // The field keeps focus: the click is the whole gesture.
              onMouseDown={(e) => e.preventDefault()}
              onClick={() => {
                setOwnText("")
                onQueryChange?.("")
                setSeen(null)
                onChange(null, null)
                field.current?.focus()
              }}
              className="absolute top-1/2 right-1 flex size-7 -translate-y-1/2 items-center justify-center rounded-sm text-muted-foreground hover:text-foreground"
            >
              <XIcon className="size-4" />
            </button>
          )}
        </div>
      }
    >
      <List
        list={list}
        text={query}
        loading={loading}
        emptyText={emptyText}
        prompt={prompt}
        create={create}
        renderOption={renderOption}
        isSelected={(v) => v === value}
        checks={false}
        onPick={pick}
        onCreate={() => choose(CREATE)}
        listId={listId}
        fieldRef={field}
      />
    </FieldList>
  )
}

/**
 * Several of many: the chosen as removable chips, and a field that narrows
 * the rest as you type. Enter takes the highlighted match; with `create`,
 * what was typed. Backspace in an empty field takes the last chip off.
 *
 * For addresses and tags typed freely, `separators` (e.g. [",", ";"]) make
 * typing one of them, Tab, or pasting a list commit what was typed through
 * `create`, and `commitOnBlur` commits it when the field loses focus, so an
 * address typed before pressing Send isn't lost.
 */
function ChipInput({
  options,
  values,
  onChange,
  onQueryChange,
  loading,
  emptyText,
  prompt,
  create,
  renderOption,
  renderChip,
  separators,
  commitOnBlur = false,
  limit,
  placeholder = "Type to find…",
  disabled,
  id,
  "aria-label": ariaLabel,
  "aria-describedby": describedBy,
  "aria-invalid": invalid,
  className,
  contentClassName,
  autoFocus,
  inputRef,
}: FieldProps & {
  values: readonly string[]
  onChange: (values: string[]) => void
  /** How a chip shows its option; its label by default. */
  renderChip?: (option: ComboboxOption) => ReactNode
  separators?: readonly string[]
  commitOnBlur?: boolean
}) {
  const listId = React.useId()
  const own = useRef<HTMLInputElement>(null)
  const field = inputRef ?? own
  const [text, setText] = useState("")
  const [open, setOpen] = useState(false)
  const { labelOf, remember } = useLabels(options)
  const rest = options.filter((o) => !values.includes(o.value))
  const list = useList({ options: rest, text, server: !!onQueryChange, limit, create, auto: true })
  const setTyped = (t: string) => {
    setText(t)
    list.reset()
    onQueryChange?.(t)
  }
  const add = (o: ComboboxOption) => {
    remember(o)
    onChange([...values, o.value])
    setTyped("")
    field.current?.focus()
  }
  // Whether it became a chip; text the caller refuses stays to be fixed.
  const commit = (typed: string) => {
    const t = typed.trim()
    return !t || (!!create && create.onCreate(t) !== false)
  }
  const commitAll = (parts: string[], rest = "") => {
    const kept = parts.filter((p) => !commit(p)).map((p) => p.trim())
    setTyped([...kept, rest].filter(Boolean).join(separators?.[0] ? `${separators[0]} ` : " "))
  }
  const choose = (v: string) => {
    if (v === CREATE) {
      if (commit(text)) setTyped("")
      return
    }
    const option = list.shown.find((o) => o.value === v)
    if (option) add(option)
  }
  const split = (t: string) => (separators?.length ? t.split(new RegExp(`[${separators.map((s) => s.replace(/[\\\]^-]/g, "\\$&")).join("")}]`)) : [t])
  const hasRows = loading || list.shown.length > 0 || !!text.trim() || (!text.trim() && !!prompt)
  const showing = open && hasRows
  return (
    <FieldList
      open={showing}
      onOpenChange={setOpen}
      contentClassName={contentClassName}
      anchor={
        <div
          data-fog-combobox-field
          className={cn(FIELD, "h-auto min-h-9 flex-wrap items-center gap-1 py-1 focus-within:border-ring focus-within:ring-[3px] focus-within:ring-ring/50", className)}
          onClick={() => field.current?.focus()}
        >
          {values.map((v) => {
            const option = labelOf(v)
            return (
              <span key={v} className="inline-flex items-center gap-1 rounded-sm bg-secondary px-1.5 py-0.5 text-xs text-secondary-foreground">
                {renderChip ? renderChip(option) : option.label}
                <button
                  type="button"
                  aria-label={`Remove ${option.label}`}
                  disabled={disabled}
                  className="rounded-sm opacity-60 hover:opacity-100"
                  onClick={(e) => {
                    e.stopPropagation()
                    onChange(values.filter((x) => x !== v))
                  }}
                >
                  <XIcon className="size-3" />
                </button>
              </span>
            )
          })}
          <SearchField
            fieldRef={field}
            open={showing}
            rows={list}
            id={id}
            aria-label={ariaLabel}
            aria-describedby={describedBy}
            aria-invalid={invalid}
            placeholder={values.length ? undefined : placeholder}
            disabled={disabled}
            autoFocus={autoFocus}
            value={text}
            onChange={(e) => {
              setOpen(true)
              const parts = split(e.target.value)
              // A separator typed: what came before it is a chip.
              if (parts.length > 1) commitAll(parts.slice(0, -1), parts[parts.length - 1] ?? "")
              else setTyped(e.target.value)
            }}
            onPaste={(e) => {
              const pasted = e.clipboardData.getData("text")
              if (!separators?.length || split(pasted).length < 2) return
              e.preventDefault()
              commitAll(split(text + pasted))
            }}
            onFocus={() => setOpen(true)}
            onBlur={() => {
              if (commitOnBlur && text.trim() && commit(text)) setTyped("")
            }}
            onOpen={() => setOpen(true)}
            onClose={() => setOpen(false)}
            onChoose={choose}
            onKeyDown={(e) => {
              if (e.key === "Backspace" && !text && values.length) onChange(values.slice(0, -1))
              else if (e.key === "Tab" && !e.shiftKey && separators?.length && text.trim()) {
                e.preventDefault()
                if (showing && list.highlighted) choose(list.highlighted)
                else if (commit(text)) setTyped("")
              }
            }}
            className="min-w-16 flex-1 bg-transparent outline-none placeholder:text-muted-foreground"
          />
        </div>
      }
    >
      <List
        list={list}
        text={text}
        loading={loading}
        emptyText={emptyText}
        prompt={prompt}
        create={create}
        renderOption={renderOption}
        isSelected={() => false}
        checks={false}
        onPick={add}
        onCreate={() => choose(CREATE)}
        listId={listId}
        fieldRef={field}
      />
    </FieldList>
  )
}

export { Autocomplete, ChipInput, Combobox, MultiCombobox }
