import { useQuery } from "@tanstack/react-query";
import { appConnectionsQuery, appTitle, connectLink, notReporting } from "@/lib/appConnections";
import { ButtonLink } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { SectionHeader } from "@/components/ui/SectionHeader";

/**
 * Settings › Apps: the apps on this fog that can report to Glass and
 * aren't connected to it. fog's operator connects each from here: the link
 * opens fog's page for that app, which asks them to confirm and brings them
 * back once the app has redeployed. Anyone else sees which they are, and
 * why one can't be connected when fog gives a reason. Nothing shows when
 * there are none, or outside fog.
 */
export function NotReporting() {
  const connections = useQuery(appConnectionsQuery());
  const waiting = notReporting(connections.data);
  if (waiting.length === 0) return null;
  const anyLink = waiting.some((c) => c.connect_url);

  return (
    <section className="space-y-4">
      <SectionHeader
        title="Not reporting yet"
        description={
          anyLink
            ? "Apps on this fog that can report to Glass. fog gives each a key of its own and redeploys it."
            : "Apps on this fog that can report to Glass. fog's operator connects each on the app's Integrations tab in fog."
        }
      />
      <Card>
        <ul className="divide-y divide-border">
          {waiting.map((connection) => {
            const link = connectLink(connection);
            return (
              <li key={connection.app} className="flex flex-col gap-2 px-4 py-3 sm:flex-row sm:items-center sm:justify-between sm:px-5">
                <div className="min-w-0">
                  <p className="text-sm font-medium text-foreground">{appTitle(connection)}</p>
                  {!link && connection.problem ? <p className="text-xs text-muted">{connection.problem}</p> : null}
                  {link && connection.restarts ? <p className="text-xs text-muted">{appTitle(connection)} stops for a moment while it redeploys.</p> : null}
                </div>
                {link ? (
                  <ButtonLink href={link} size="sm" variant="secondary" className="shrink-0" aria-label={`Connect ${appTitle(connection)}`}>
                    Connect
                  </ButtonLink>
                ) : null}
              </li>
            );
          })}
        </ul>
      </Card>
    </section>
  );
}
